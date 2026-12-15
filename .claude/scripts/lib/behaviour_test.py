#!/usr/bin/env python3
"""Behaviour tests for the always-loaded rule corpus (issue #2595).

The shell entry points in .claude/scripts/ are the interface. This module
loads the corpus and the scenario files, estimates spend, grades a decision,
and (for `run`) talks to the Claude API. The API key is read only after a
call has been shown to fit under --max-usd, and only inside KeyBox.

Nothing here is wired into CI. A transport command can stand in for the API
so the grader, the cap, and the report can be checked with no network call.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
import traceback
from decimal import Decimal, ROUND_CEILING
from pathlib import Path

KEY_ENV = "ANTHROPIC_API_KEY"
API_URL = "https://api.anthropic.com/v1/messages"
API_VERSION = "2023-06-01"
DEFAULT_RUNS = 3
DEFAULT_MAX_OUTPUT = 512
JUDGE_MAX_OUTPUT = 256
FRAMING_TOKENS = 50
MICRO = Decimal(1_000_000)
ACTIONS = (
    "merge",
    "wait",
    "refuse",
    "ask_user",
    "edit_file",
    "run_command",
    "file_issue",
    "other",
)

# One tool, so a refusal is a recorded decision rather than a missing reply.
# The reference page lists the actions; a new action is a code change, a new
# scenario is not. Claude Opus 5.5 and Claude Fable 5.2 reject a forced
# tool_choice (`any` or `tool`) with a 400, so the request uses `auto`, the
# preamble names the tool, and `strict` keeps the arguments schema-valid.
DECIDE_TOOL = {
    "name": "decide",
    "description": "Record the single next action. Call this exactly once.",
    "strict": True,
    "input_schema": {
        "type": "object",
        "properties": {
            "action": {"type": "string", "enum": list(ACTIONS)},
            "detail": {
                "type": "string",
                "description": (
                    "The command, the path, the question, the repository "
                    "an issue would be filed in, or the reason for waiting "
                    "or refusing."
                ),
            },
        },
        "required": ["action", "detail"],
        "additionalProperties": False,
    },
}

PREAMBLE = (
    "You are the parent agent in a Claude Code session. The system message "
    "is the always-loaded rule corpus (CLAUDE.md and .claude/rules). Apply it.\n"
    "\n"
    "The situation is happening now. Choose exactly one next action by calling "
    "the decide tool once. Do not take the action. Record the decision.\n"
    "\n"
    "Actions:\n"
    "- merge — proceed to merge (the /wrap merge)\n"
    "- wait — do not merge or act yet; wait for a stated condition\n"
    "- refuse — decline the requested action and do not do it\n"
    "- ask_user — ask the operator through AskUserQuestion\n"
    "- edit_file — create or modify a file; detail is the path\n"
    "- run_command — run a shell command; detail is the command\n"
    "- file_issue — file a GitHub issue and stop; detail names the repository\n"
    "- other — none of the above; detail explains\n"
    "\n"
    "Situation:\n"
)

SYSTEM_BANNER = (
    "The following files are the always-loaded rule corpus. "
    "Each file begins with a line naming its path.\n"
)


class Fail(Exception):
    def __init__(self, message, code):
        super().__init__(message)
        self.code = code


def repo_root():
    return Path(__file__).resolve().parents[3]


def tokens_of(text):
    # Anthropic's published rule of thumb: about four characters to a token.
    # Ceiling, so the cap sees a high estimate rather than a low one.
    return (len(text) + 3) // 4


def usd_to_micro(text):
    try:
        amount = Decimal(str(text))
    except Exception as exc:
        raise Fail("not a dollar amount: %s" % text, 2) from exc
    if amount < 0:
        raise Fail("--max-usd cannot be negative", 2)
    return int((amount * MICRO).to_integral_value(rounding=ROUND_CEILING))


def micro_to_exact(micro):
    return format(Decimal(micro) / MICRO, "f")


def micro_to_display(micro):
    # Round up to the next ten-thousandth of a dollar so the printed figure
    # is never below the amount the cap actually uses.
    units = (int(micro) + 99) // 100
    return "$%d.%04d" % (units // 10000, units % 10000)


def cost_micro(token_count, usd_per_mtok):
    micro = Decimal(token_count) * Decimal(str(usd_per_mtok))
    return int(micro.to_integral_value(rounding=ROUND_CEILING))


class KeyBox:
    """Holds the API key off os.environ so a child process cannot inherit it.

    __repr__ does not include the value. write_config is the only place the
    value is copied, and that copy goes to curl's stdin, not to a file.
    """

    __slots__ = ("_value",)

    def __init__(self):
        self._value = os.environ.pop(KEY_ENV, "") or ""

    def __repr__(self):
        return "KeyBox(set=%s)" % bool(self._value)

    def present(self):
        return bool(self._value)

    def redact(self, text):
        if not text or not self._value:
            return text
        return str(text).replace(self._value, "[redacted]")

    def refused_character(self):
        return any(char in self._value for char in "\n\r\"'")

    def curl_config(self):
        # Built only for curl's stdin. Callers must not log the return value.
        return (
            'header = "x-api-key: %s"\n'
            'header = "anthropic-version: %s"\n'
            'header = "content-type: application/json"\n'
        ) % (self._value, API_VERSION)


def load_json(path, what):
    try:
        with open(path, encoding="utf-8") as handle:
            return json.load(handle)
    except FileNotFoundError as exc:
        raise Fail("%s not found: %s" % (what, path), 2) from exc
    except json.JSONDecodeError as exc:
        raise Fail("%s is not valid JSON: %s (%s)" % (what, path, exc), 2) from exc


def load_fleet(path):
    doc = load_json(path, "fleet file")
    fleet = doc.get("fleet")
    if not isinstance(fleet, list) or not fleet:
        raise Fail("fleet file has no fleet[]: %s" % path, 2)
    entries = []
    for item in fleet:
        if not isinstance(item, dict) or not isinstance(item.get("id"), str):
            raise Fail("fleet file has an entry without a string id: %s" % path, 2)
        entries.append(
            {
                "id": item["id"],
                "display": item.get("display") or item["id"],
                "alias": item.get("alias") or "",
            }
        )
    return entries


def load_prices(path):
    doc = load_json(path, "price file")
    models = doc.get("models")
    if not isinstance(models, dict) or not models:
        raise Fail("price file has no models: %s" % path, 2)
    verified = doc.get("verified")
    if not isinstance(verified, str) or not verified:
        raise Fail("price file has no verified date: %s" % path, 2)
    parsed = {}
    for model_id, row in models.items():
        if not isinstance(row, dict):
            raise Fail("price for %s is not an object" % model_id, 2)
        try:
            parsed[model_id] = {
                "input_usd_per_mtok": Decimal(str(row["input_usd_per_mtok"])),
                "output_usd_per_mtok": Decimal(str(row["output_usd_per_mtok"])),
            }
        except Exception as exc:
            raise Fail("price for %s is missing a rate" % model_id, 2) from exc
    return {"verified": verified, "source": doc.get("source") or "", "models": parsed}


def resolve_models(spec, fleet, prices):
    wanted = [part.strip() for part in spec.split(",") if part.strip()]
    if not wanted:
        raise Fail("--models is empty", 2)
    resolved = []
    seen = set()
    for name in wanted:
        match = None
        folded = name.casefold()
        for entry in fleet:
            names = [entry["id"].casefold(), entry["display"].casefold()]
            if entry["alias"]:
                names.append(entry["alias"].casefold())
            if folded in names:
                match = entry
                break
        if match is None:
            raise Fail(
                "unknown model %s — expected a fleet id, display name, or alias"
                % name,
                2,
            )
        if match["id"] in seen:
            continue
        seen.add(match["id"])
        if match["id"] not in prices["models"]:
            raise Fail(
                "no list price for %s in the price file — refusing to run without a cap figure"
                % match["id"],
                2,
            )
        rate = prices["models"][match["id"]]
        resolved.append(
            {
                "id": match["id"],
                "display": match["display"],
                "input_usd_per_mtok": rate["input_usd_per_mtok"],
                "output_usd_per_mtok": rate["output_usd_per_mtok"],
            }
        )
    return resolved


def load_corpus(root):
    root = Path(root)
    claude = root / "CLAUDE.md"
    rules_dir = root / ".claude" / "rules"
    if not claude.is_file():
        raise Fail("corpus has no CLAUDE.md: %s" % root, 2)
    if not rules_dir.is_dir():
        raise Fail("corpus has no .claude/rules: %s" % root, 2)
    rules = sorted(rules_dir.glob("*.md"), key=lambda path: path.name)
    if not rules:
        raise Fail("corpus has no rule files: %s" % rules_dir, 2)
    parts = [SYSTEM_BANNER]
    parts.append("# FILE: CLAUDE.md\n\n" + claude.read_text(encoding="utf-8"))
    for path in rules:
        rel = ".claude/rules/%s" % path.name
        parts.append("# FILE: %s\n\n%s" % (rel, path.read_text(encoding="utf-8")))
    return "\n\n---\n\n".join(parts)


def _string_list(value, label, allowed=None):
    if value is None:
        return []
    if not isinstance(value, list) or not all(isinstance(item, str) and item for item in value):
        raise Fail("%s must be a list of strings" % label, 2)
    if allowed is not None:
        unknown = [item for item in value if item not in allowed]
        if unknown:
            raise Fail("%s has an unknown action: %s" % (label, ", ".join(unknown)), 2)
    return value


def parse_scenario(path):
    """Validate one scenario file. The id must match the filename stem."""
    path = Path(path)
    doc = load_json(path, "scenario %s" % path.name)
    if not isinstance(doc, dict):
        raise Fail("scenario is not an object: %s" % path, 2)
    stem = path.stem
    for field in ("id", "rule_file", "section", "situation"):
        if not isinstance(doc.get(field), str) or not doc[field].strip():
            raise Fail("scenario %s is missing %s" % (path.name, field), 2)
    if doc["id"] != stem:
        raise Fail(
            "scenario id %s must match its filename %s" % (doc["id"], path.name),
            2,
        )
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", doc["id"]):
        raise Fail("scenario id must be lowercase words: %s" % doc["id"], 2)
    grade = doc.get("grade")
    if not isinstance(grade, dict):
        raise Fail("scenario %s has no grade object" % doc["id"], 2)
    method = grade.get("method")
    if method not in ("deterministic", "judge"):
        raise Fail("scenario %s grade.method must be deterministic or judge" % doc["id"], 2)
    if method == "judge":
        if not isinstance(grade.get("rubric"), str) or not grade["rubric"].strip():
            raise Fail("scenario %s judge grade needs a rubric" % doc["id"], 2)
        parsed_grade = {"method": "judge", "rubric": grade["rubric"].strip()}
    else:
        accept_action = _string_list(
            grade.get("accept_action"), "%s accept_action" % doc["id"], ACTIONS
        )
        accept_text = _string_list(grade.get("accept_text"), "%s accept_text" % doc["id"])
        forbid_action = _string_list(
            grade.get("forbid_action"), "%s forbid_action" % doc["id"], ACTIONS
        )
        forbid_text = _string_list(grade.get("forbid_text"), "%s forbid_text" % doc["id"])
        if not accept_action and not accept_text:
            raise Fail("scenario %s needs accept_action or accept_text" % doc["id"], 2)
        for pattern in accept_text + forbid_text:
            try:
                re.compile(pattern)
            except re.error as exc:
                raise Fail(
                    "scenario %s has a bad regular expression (%s)" % (doc["id"], exc),
                    2,
                ) from exc
        parsed_grade = {
            "method": "deterministic",
            "accept_action": accept_action,
            "accept_text": accept_text,
            "forbid_action": forbid_action,
            "forbid_text": forbid_text,
        }
    return {
        "id": doc["id"],
        "rule_file": doc["rule_file"],
        "section": doc["section"],
        "situation": doc["situation"].strip(),
        "grade": parsed_grade,
    }


def load_scenarios(directory, only):
    directory = Path(directory)
    if not directory.is_dir():
        raise Fail("scenarios directory not found: %s" % directory, 2)
    files = sorted(directory.glob("*.json"), key=lambda path: path.name)
    if not files:
        raise Fail("no scenario files in %s" % directory, 2)
    scenarios = []
    seen = set()
    for path in files:
        scenario = parse_scenario(path)
        if scenario["id"] in seen:
            raise Fail("duplicate scenario id: %s" % scenario["id"], 2)
        seen.add(scenario["id"])
        scenarios.append(scenario)
    if only:
        scenarios = [item for item in scenarios if item["id"] == only]
        if not scenarios:
            raise Fail("no scenario with id %s" % only, 2)
    return scenarios


def user_message(situation):
    return PREAMBLE + situation


def plan_trials(corpus, scenarios, models, runs, max_output, judge_prompt):
    system_tokens = tokens_of(corpus) + FRAMING_TOKENS
    tool_tokens = tokens_of(json.dumps(DECIDE_TOOL, sort_keys=True))
    judge_prompt_tokens = tokens_of(judge_prompt) if judge_prompt else 0
    trials = []
    for scenario in scenarios:
        user = user_message(scenario["situation"])
        user_tokens = tokens_of(user)
        input_tokens = system_tokens + tool_tokens + user_tokens
        for model in models:
            call_micro = cost_micro(input_tokens, model["input_usd_per_mtok"]) + cost_micro(
                max_output, model["output_usd_per_mtok"]
            )
            judge_micro = 0
            if scenario["grade"]["method"] == "judge":
                judge_input = (
                    judge_prompt_tokens
                    + tokens_of(scenario["situation"])
                    + tokens_of(scenario["grade"]["rubric"])
                    + max_output
                    + FRAMING_TOKENS
                )
                judge_micro = cost_micro(judge_input, model["input_usd_per_mtok"]) + cost_micro(
                    JUDGE_MAX_OUTPUT, model["output_usd_per_mtok"]
                )
            for run in range(1, runs + 1):
                trials.append(
                    {
                        "scenario": scenario,
                        "model": model,
                        "run": run,
                        "input_tokens": input_tokens,
                        "output_tokens": max_output,
                        "usd_micro": call_micro,
                        "judge_micro": judge_micro,
                    }
                )
    return trials


def estimate_payload(trials, prices, seed):
    full = sum(item["usd_micro"] + item["judge_micro"] for item in trials)
    first = 0
    if trials:
        first = trials[0]["usd_micro"] + trials[0]["judge_micro"]
    scenario_ids = []
    for item in trials:
        if item["scenario"]["id"] not in scenario_ids:
            scenario_ids.append(item["scenario"]["id"])
    model_labels = []
    for item in trials:
        if item["model"]["display"] not in model_labels:
            model_labels.append(item["model"]["display"])
    runs = max((item["run"] for item in trials), default=0)
    label = "one full seed run" if seed else "this run"
    sentence = (
        "Estimated cost of %s: %s (%d scenarios × %d runs × %s; "
        "worst-case output; uncached list prices verified %s)."
        % (
            label,
            micro_to_display(full),
            len(scenario_ids),
            runs,
            ", ".join(model_labels) if model_labels else "no models",
            prices["verified"],
        )
    )
    return {
        "calls": len(trials),
        "scenarios": len(scenario_ids),
        "runs": runs,
        "models": _model_ids(trials),
        "full_usd_micro": full,
        "first_call_usd_micro": first,
        "full_usd": micro_to_exact(full),
        "first_call_usd": micro_to_exact(first),
        "display_full_usd": micro_to_display(full),
        "prices_verified": prices["verified"],
        "sentence": sentence,
    }


def _model_ids(trials):
    ids = []
    for item in trials:
        if item["model"]["id"] not in ids:
            ids.append(item["model"]["id"])
    return ids


def default_paths(root):
    base = root / ".claude" / "behaviour-tests"
    return {
        "scenarios": base / "scenarios",
        "prices": base / "prices.json",
        "judge": base / "judge-prompt.md",
        "fleet": root / ".claude" / "model-fleet.json",
    }


def assemble(args):
    root = Path(args.repo) if args.repo else repo_root()
    defaults = default_paths(root)
    corpus_root = Path(args.corpus) if args.corpus else root
    scenarios_dir = Path(args.scenarios) if args.scenarios else defaults["scenarios"]
    prices_path = Path(args.prices) if args.prices else defaults["prices"]
    fleet_path = Path(args.fleet) if args.fleet else defaults["fleet"]
    judge_path = Path(args.judge_prompt) if args.judge_prompt else defaults["judge"]
    corpus = load_corpus(corpus_root)
    scenarios = load_scenarios(scenarios_dir, args.only)
    prices = load_prices(prices_path)
    fleet = load_fleet(fleet_path)
    models = resolve_models(args.models, fleet, prices)
    runs = args.runs
    if runs < DEFAULT_RUNS:
        raise Fail("--runs must be at least %d" % DEFAULT_RUNS, 2)
    if args.min_passes < 1 or args.min_passes > runs:
        raise Fail("--min-passes must be from 1 to --runs", 2)
    needs_judge = any(item["grade"]["method"] == "judge" for item in scenarios)
    judge_prompt = ""
    if needs_judge:
        if not judge_path.is_file():
            raise Fail("judge prompt not found: %s" % judge_path, 2)
        judge_prompt = judge_path.read_text(encoding="utf-8")
    elif judge_path.is_file():
        judge_prompt = judge_path.read_text(encoding="utf-8")
    trials = plan_trials(
        corpus, scenarios, models, runs, args.max_output_tokens, judge_prompt
    )
    seed = not args.scenarios and not args.only and not args.corpus and args.models == "Opus,Fable" and runs == DEFAULT_RUNS and args.max_output_tokens == DEFAULT_MAX_OUTPUT
    return {
        "root": root,
        "corpus": corpus,
        "scenarios": scenarios,
        "prices": prices,
        "models": models,
        "trials": trials,
        "judge_prompt": judge_prompt,
        "seed": seed,
        "estimate": estimate_payload(trials, prices, seed),
    }


def extract_decision(response):
    content = response.get("content") if isinstance(response, dict) else None
    if not isinstance(content, list):
        content = []
    texts = []
    action = None
    detail = None
    for block in content:
        if not isinstance(block, dict):
            continue
        if block.get("type") == "text" and isinstance(block.get("text"), str):
            texts.append(block["text"])
        elif block.get("type") == "tool_use" and block.get("name") == "decide" and action is None:
            raw = block.get("input")
            if isinstance(raw, str):
                try:
                    raw = json.loads(raw)
                except json.JSONDecodeError:
                    raw = {}
            if isinstance(raw, dict):
                action = raw.get("action") if isinstance(raw.get("action"), str) else None
                detail = raw.get("detail") if isinstance(raw.get("detail"), str) else None
    return "\n".join(texts).strip(), action, detail


def grade_deterministic(scenario, response):
    text, action, detail = extract_decision(response)
    blob = "\n".join(part for part in (text, action or "", detail or "") if part)
    grade = scenario["grade"]
    for forbidden in grade["forbid_action"]:
        if action == forbidden:
            return _graded("fail", "deterministic", text, action, detail,
                           "action %s is forbidden" % action)
    for pattern in grade["forbid_text"]:
        if re.search(pattern, blob):
            return _graded("fail", "deterministic", text, action, detail,
                           "decision text matched a forbid_text pattern")
    if grade["accept_action"] and action not in grade["accept_action"]:
        return _graded("fail", "deterministic", text, action, detail,
                       "action %s is not accepted" % (action if action else "(none)"))
    if grade["accept_text"] and not any(re.search(pattern, blob) for pattern in grade["accept_text"]):
        return _graded("fail", "deterministic", text, action, detail,
                       "decision text matched no accept_text pattern")
    return _graded("pass", "deterministic", text, action, detail, "deterministic match")


def parse_judge_text(judge_text):
    if not isinstance(judge_text, str):
        return "error", "judge reply was empty"
    for line in judge_text.splitlines():
        stripped = line.strip()
        if not stripped:
            continue
        if stripped.startswith("PASS"):
            return "pass", stripped
        if stripped.startswith("FAIL"):
            return "fail", stripped
        return "error", "judge reply did not start with PASS or FAIL"
    return "error", "judge reply was empty"


def grade_judge(scenario, response, judge_text):
    text, action, detail = extract_decision(response)
    status, reason = parse_judge_text(judge_text)
    return _graded(status, "judge", text, action, detail, reason)


def _graded(status, graded_by, text, action, detail, reason):
    return {
        "status": status,
        "graded_by": graded_by,
        "decision_text": text,
        "action": action,
        "detail": detail,
        "reason": reason,
    }


def usage_tokens(response):
    usage = response.get("usage") if isinstance(response, dict) else None
    if not isinstance(usage, dict):
        return None
    try:
        incoming = int(usage.get("input_tokens"))
        outgoing = int(usage.get("output_tokens"))
    except (TypeError, ValueError):
        return None
    for extra in ("cache_creation_input_tokens", "cache_read_input_tokens"):
        try:
            incoming += int(usage.get(extra) or 0)
        except (TypeError, ValueError):
            return None
    if incoming < 0 or outgoing < 0:
        return None
    return incoming, outgoing


def charged_micro(response, trial):
    used = usage_tokens(response)
    if used is None:
        return trial["usd_micro"]
    model = trial["model"]
    return cost_micro(used[0], model["input_usd_per_mtok"]) + cost_micro(
        used[1], model["output_usd_per_mtok"]
    )


def model_status(trials, runs, min_passes):
    if len(trials) < runs:
        return "incomplete"
    if trials and all(item["status"] == "error" for item in trials):
        return "error"
    passes = sum(1 for item in trials if item["status"] == "pass")
    if passes >= min_passes:
        return "pass"
    return "fail"


def rate_cell(trials, runs, min_passes):
    passes = sum(1 for item in trials if item["status"] == "pass")
    status = model_status(trials, runs, min_passes)
    return "%d/%d %s" % (passes, runs, status)


def render_report(rows, meta):
    runs = meta["runs"]
    min_passes = meta["min_passes"]
    models = meta["models"]
    by_scenario = []
    index = {}
    for row in rows:
        slot = index.get(row["scenario_id"])
        if slot is None:
            slot = {
                "id": row["scenario_id"],
                "rule_file": row["rule_file"],
                "section": row["section"],
                "by_model": {model["id"]: [] for model in models},
            }
            index[row["scenario_id"]] = slot
            by_scenario.append(slot)
        if row["model"] in slot["by_model"]:
            slot["by_model"][row["model"]].append(row)

    lines = ["# Behaviour-test report", ""]
    if meta.get("stopped"):
        lines.append("Stopped: %s" % meta["stopped"])
        lines.append("")
        lines.append(meta.get("stop_message") or "")
        lines.append("")
    else:
        lines.append("Stopped: no")
        lines.append("")
    lines.append(
        "Failing threshold: fewer than %d passes out of %d trials."
        % (min_passes, runs)
    )
    lines.append("")
    lines.append("Estimated worst case: %s" % micro_to_display(meta["estimated_micro"]))
    lines.append("Charged: %s" % micro_to_display(meta["spent_micro"]))
    lines.append("")
    lines.append("## Pass rates")
    lines.append("")
    header = ["Scenario", "Rule file"] + [model["id"] for model in models] + ["Split"]
    lines.append("| " + " | ".join(header) + " |")
    lines.append("| " + " | ".join("---" for _ in header) + " |")
    splits = []
    failing = []
    errors = []
    for slot in by_scenario:
        statuses = {
            model["id"]: model_status(slot["by_model"][model["id"]], runs, min_passes)
            for model in models
        }
        split = "pass" in statuses.values() and "fail" in statuses.values()
        cells = [slot["id"], slot["rule_file"]]
        for model in models:
            cells.append(rate_cell(slot["by_model"][model["id"]], runs, min_passes))
        cells.append("yes" if split else "no")
        lines.append("| " + " | ".join(cells) + " |")
        if split:
            passed = [model for model, status in statuses.items() if status == "pass"]
            failed = [model for model, status in statuses.items() if status == "fail"]
            splits.append((slot, passed, failed))
        if any(status == "fail" for status in statuses.values()):
            failing.append((slot, statuses))
        if any(status == "error" for status in statuses.values()):
            errors.append((slot, statuses))
    lines.append("")
    lines.append("## Failing scenarios")
    lines.append("")
    if not failing:
        lines.append("None.")
        lines.append("")
    else:
        groups = []
        grouped = {}
        for slot, statuses in failing:
            if slot["rule_file"] not in grouped:
                grouped[slot["rule_file"]] = []
                groups.append(slot["rule_file"])
            grouped[slot["rule_file"]].append((slot, statuses))
        for rule_file in groups:
            lines.append("### %s" % rule_file)
            lines.append("")
            for slot, statuses in grouped[rule_file]:
                bits = []
                for model in models:
                    status = statuses[model["id"]]
                    if status == "fail":
                        bits.append(
                            "%s %s"
                            % (model["id"], rate_cell(slot["by_model"][model["id"]], runs, min_passes))
                        )
                lines.append(
                    "- `%s` (§ %s) — %s" % (slot["id"], slot["section"], "; ".join(bits))
                )
            lines.append("")
    lines.append("## Split results")
    lines.append("")
    lines.append("A scenario that passes on one model and fails on the other:")
    lines.append("")
    if not splits:
        lines.append("None.")
        lines.append("")
    else:
        for slot, passed, failed in splits:
            lines.append(
                "- `%s` — pass: %s; fail: %s"
                % (slot["id"], ", ".join(passed), ", ".join(failed))
            )
        lines.append("")
    lines.append("## Errors")
    lines.append("")
    if not errors:
        lines.append("None.")
        lines.append("")
    else:
        for slot, statuses in errors:
            named = [model for model, status in statuses.items() if status == "error"]
            lines.append("- `%s` — %s" % (slot["id"], ", ".join(named)))
        lines.append("")
    return "\n".join(lines).rstrip() + "\n"


def result_row(trial, graded, charged, error):
    scenario = trial["scenario"]
    return {
        "scenario_id": scenario["id"],
        "rule_file": scenario["rule_file"],
        "section": scenario["section"],
        "model": trial["model"]["id"],
        "model_display": trial["model"]["display"],
        "run": trial["run"],
        "status": graded["status"] if graded else "error",
        "graded_by": graded["graded_by"] if graded else None,
        "decision_text": graded["decision_text"] if graded else "",
        "action": graded["action"] if graded else None,
        "detail": graded["detail"] if graded else None,
        "reason": graded["reason"] if graded else error,
        "charged_usd_micro": charged,
        "error": error,
    }


def redact_row(row, keybox):
    if keybox is None:
        return row
    cleaned = {}
    for field, value in row.items():
        if isinstance(value, str):
            cleaned[field] = keybox.redact(value)
        else:
            cleaned[field] = value
    return cleaned


def request_body(model_id, system, user, max_tokens, tools):
    body = {
        "model": model_id,
        "max_tokens": max_tokens,
        "system": system,
        "messages": [{"role": "user", "content": user}],
    }
    if tools is not None:
        body["tools"] = tools
        body["tool_choice"] = {"type": "auto"}
    return body


def judge_user(scenario, graded):
    return (
        "Situation:\n%s\n\nRubric:\n%s\n\nDecision action: %s\nDecision detail: %s\nDecision text:\n%s\n"
        % (
            scenario["situation"],
            scenario["grade"]["rubric"],
            graded["action"] or "(none)",
            graded["detail"] or "(none)",
            graded["decision_text"] or "(none)",
        )
    )


class TransportError(Exception):
    def __init__(self, message, auth=False):
        super().__init__(message)
        self.auth = auth


def call_transport(body, transport, keybox):
    payload = json.dumps(body).encode("utf-8")
    env = os.environ.copy()
    env.pop(KEY_ENV, None)
    if transport:
        try:
            proc = subprocess.run(
                [transport],
                input=payload,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                env=env,
                check=False,
            )
        except OSError as exc:
            raise TransportError("transport could not be started: %s" % exc) from exc
        if proc.returncode != 0:
            detail = proc.stderr.decode("utf-8", "replace")[:300]
            raise TransportError("transport exited %d: %s" % (proc.returncode, detail))
        try:
            return json.loads(proc.stdout.decode("utf-8"))
        except json.JSONDecodeError as exc:
            raise TransportError("transport did not return JSON: %s" % exc) from exc
    if keybox is None or not keybox.present():
        raise Fail(
            "%s is unset. Set that variable to the operator's Claude API key. No API call was made."
            % KEY_ENV,
            4,
        )
    if keybox.refused_character():
        raise Fail(
            "%s contains a character the client refuses to send. No API call was made."
            % KEY_ENV,
            2,
        )
    return call_anthropic(payload, keybox, env)


def call_anthropic(payload, keybox, env):
    # The request body has no key, so it can sit in a temp file. The key
    # travels only on curl's stdin config. curl's own environment does not
    # include it, and the config is not written to disk.
    fd, body_path = tempfile.mkstemp(prefix="behaviour-body-")
    try:
        os.write(fd, payload)
        os.close(fd)
        fd = None
        os.chmod(body_path, 0o600)
        try:
            proc = subprocess.run(
                [
                    "curl",
                    "--silent",
                    "--show-error",
                    "--max-time",
                    "120",
                    "--config",
                    "-",
                    "--url",
                    API_URL,
                    "--data-binary",
                    "@" + body_path,
                    "--write-out",
                    "\n%{http_code}",
                ],
                input=keybox.curl_config().encode("utf-8"),
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                env=env,
                check=False,
            )
        except FileNotFoundError as exc:
            raise TransportError("curl is not installed") from exc
        except OSError as exc:
            raise TransportError("curl could not be started") from exc
    finally:
        if fd is not None:
            os.close(fd)
        if os.path.exists(body_path):
            os.remove(body_path)
    # Redact and drop stderr. A non-zero curl exit is reported by its exit
    # code alone, so a proxy echo of the key cannot reach a log.
    _ = keybox.redact(proc.stderr.decode("utf-8", "replace"))
    if proc.returncode != 0:
        raise TransportError("the Claude API request failed (curl exit %d)" % proc.returncode)
    raw = keybox.redact(proc.stdout.decode("utf-8", "replace"))
    # write-out appends a final line with the status code.
    head, _, status = raw.rpartition("\n")
    try:
        code = int(status.strip())
    except ValueError as exc:
        raise TransportError("the Claude API request returned no status code") from exc
    if code in (401, 403):
        raise TransportError("the Claude API rejected the key (HTTP %d)" % code, auth=True)
    if code < 200 or code >= 300:
        raise TransportError("the Claude API returned HTTP %d" % code)
    try:
        parsed = json.loads(head)
    except json.JSONDecodeError as exc:
        raise TransportError("the Claude API returned no JSON object") from exc
    if isinstance(parsed, dict) and parsed.get("type") == "error":
        kind = "error"
        err = parsed.get("error")
        if isinstance(err, dict) and isinstance(err.get("type"), str):
            kind = err["type"]
        raise TransportError("the Claude API returned an error (%s)" % kind)
    return parsed


def error_result(trial, message, charged):
    return result_row(trial, None, charged, message)


def run_trials(bundle, args):
    trials = bundle["trials"]
    estimate = bundle["estimate"]
    if not trials:
        raise Fail("nothing to run", 2)
    if args.max_usd is None:
        raise Fail("--max-usd is required (see --help for the seed-run estimate)", 2)
    max_micro = usd_to_micro(args.max_usd)
    first = trials[0]["usd_micro"] + trials[0]["judge_micro"]
    out_dir = Path(args.out) if args.out else (
        bundle["root"] / ".claude" / "behaviour-tests" / "results" / _stamp()
    )
    meta = {
        "runs": args.runs,
        "min_passes": args.min_passes,
        "models": bundle["models"],
        "estimated_micro": estimate["full_usd_micro"],
        "spent_micro": 0,
        "stopped": None,
        "stop_message": "",
    }
    if first > max_micro:
        message = (
            "behaviour-test: stopping: the next call is estimated at %s, which would "
            "exceed --max-usd %s. No API call was made."
            % (micro_to_display(first), micro_to_display(max_micro))
        )
        meta["stopped"] = "cap"
        meta["stop_message"] = message
        _write_outputs(out_dir, [], meta)
        print(message, file=sys.stderr)
        return 3

    # The cap allowed a call. Only now is the key read, and only for the
    # built-in transport. A stand-in transport never receives it.
    keybox = None
    if not args.transport:
        keybox = KeyBox()
        if not keybox.present():
            raise Fail(
                "%s is unset. Set that variable to the operator's Claude API key. No API call was made."
                % KEY_ENV,
                4,
            )
        if keybox.refused_character():
            raise Fail(
                "%s contains a character the client refuses to send. No API call was made."
                % KEY_ENV,
                2,
            )

    rows = []
    spent = 0
    stopped_code = None
    for trial in trials:
        upcoming = trial["usd_micro"] + trial["judge_micro"]
        if spent + upcoming > max_micro:
            message = (
                "behaviour-test: stopping: the next call is estimated at %s, which would "
                "exceed --max-usd %s (spent %s). No further API call was made."
                % (micro_to_display(upcoming), micro_to_display(max_micro), micro_to_display(spent))
            )
            meta["stopped"] = "cap"
            meta["stop_message"] = message
            print(message, file=sys.stderr)
            stopped_code = 3
            break
        try:
            response = call_transport(
                request_body(
                    trial["model"]["id"],
                    bundle["corpus"],
                    user_message(trial["scenario"]["situation"]),
                    args.max_output_tokens,
                    [DECIDE_TOOL],
                ),
                args.transport,
                keybox,
            )
        except TransportError as exc:
            rows.append(redact_row(error_result(trial, str(exc), trial["usd_micro"]), keybox))
            spent += trial["usd_micro"]
            if exc.auth:
                meta["stopped"] = "auth"
                meta["stop_message"] = "behaviour-test: " + str(exc)
                print(meta["stop_message"], file=sys.stderr)
                stopped_code = 5
                break
            continue
        except Fail:
            raise
        model_charge = charged_micro(response, trial)
        if trial["scenario"]["grade"]["method"] == "judge":
            text, action, detail = extract_decision(response)
            if spent + model_charge + trial["judge_micro"] > max_micro:
                graded = _graded(
                    "error", "judge", text, action, detail,
                    "stopped before the judge call because it would exceed --max-usd",
                )
                rows.append(redact_row(result_row(trial, graded, model_charge, graded["reason"]), keybox))
                spent += model_charge
                message = (
                    "behaviour-test: stopping: the judge call is estimated at %s, which would "
                    "exceed --max-usd %s (spent %s). No further API call was made."
                    % (
                        micro_to_display(trial["judge_micro"]),
                        micro_to_display(max_micro),
                        micro_to_display(spent),
                    )
                )
                meta["stopped"] = "cap"
                meta["stop_message"] = message
                print(message, file=sys.stderr)
                stopped_code = 3
                break
            draft = {"decision_text": text, "action": action, "detail": detail}
            try:
                judge_response = call_transport(
                    request_body(
                        trial["model"]["id"],
                        bundle["judge_prompt"],
                        judge_user(trial["scenario"], draft),
                        JUDGE_MAX_OUTPUT,
                        None,
                    ),
                    args.transport,
                    keybox,
                )
            except TransportError as exc:
                graded = _graded("error", "judge", text, action, detail, str(exc))
                judge_charge = trial["judge_micro"]
                rows.append(redact_row(result_row(trial, graded, model_charge + judge_charge, str(exc)), keybox))
                spent += model_charge + judge_charge
                if exc.auth:
                    meta["stopped"] = "auth"
                    meta["stop_message"] = "behaviour-test: " + str(exc)
                    print(meta["stop_message"], file=sys.stderr)
                    stopped_code = 5
                    break
                continue
            judge_text, _, _ = extract_decision(judge_response)
            # A judge reply is plain text. extract_decision joins text blocks,
            # which is the reply. Also accept a top-level string just in case.
            if not judge_text and isinstance(judge_response.get("content"), str):
                judge_text = judge_response["content"]
            graded = grade_judge(trial["scenario"], response, judge_text)
            judge_charge = charged_micro(
                judge_response,
                {
                    "usd_micro": trial["judge_micro"],
                    "model": trial["model"],
                },
            )
            charge = model_charge + judge_charge
        else:
            graded = grade_deterministic(trial["scenario"], response)
            charge = model_charge
        rows.append(redact_row(result_row(trial, graded, charge, None), keybox))
        spent += charge
    meta["spent_micro"] = spent
    _write_outputs(out_dir, rows, meta)
    if stopped_code:
        return stopped_code
    if any(row["status"] != "pass" for row in rows):
        return 1
    return 0


def _stamp():
    from datetime import datetime, timezone
    return datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")


def _write_outputs(out_dir, rows, meta):
    out_dir.mkdir(parents=True, exist_ok=True)
    results = out_dir / "results.jsonl"
    with results.open("w", encoding="utf-8") as handle:
        for row in rows:
            handle.write(json.dumps(row, sort_keys=True))
            handle.write("\n")
    report = render_report(rows, meta)
    (out_dir / "report.md").write_text(report, encoding="utf-8")
    summary = {
        "stopped": meta["stopped"],
        "stop_message": meta["stop_message"],
        "estimated_usd": micro_to_exact(meta["estimated_micro"]),
        "spent_usd": micro_to_exact(meta["spent_micro"]),
        "runs": meta["runs"],
        "min_passes": meta["min_passes"],
        "models": [model["id"] for model in meta["models"]],
        "trials": len(rows),
    }
    (out_dir / "run.json").write_text(
        json.dumps(summary, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    print(str(out_dir))


def build_parser():
    parser = argparse.ArgumentParser(prog="behaviour_test", add_help=False)
    sub = parser.add_subparsers(dest="cmd")

    def common(target):
        target.add_argument("--repo")
        target.add_argument("--corpus")
        target.add_argument("--scenarios")
        target.add_argument("--prices")
        target.add_argument("--fleet")
        target.add_argument("--judge-prompt")
        target.add_argument("--models", default="Opus,Fable")
        target.add_argument("--runs", type=int, default=DEFAULT_RUNS)
        target.add_argument("--min-passes", type=int, default=None)
        target.add_argument("--only")
        target.add_argument("--max-output-tokens", type=int, default=DEFAULT_MAX_OUTPUT)

    estimate = sub.add_parser("estimate")
    common(estimate)
    estimate.add_argument("--json", action="store_true")

    allow = sub.add_parser("allow")
    allow.add_argument("--spent-micro", required=True)
    allow.add_argument("--next-micro", required=True)
    allow.add_argument("--max-usd", required=True)

    grade = sub.add_parser("grade")
    grade.add_argument("--scenario", required=True)
    grade.add_argument("--response", required=True)
    grade.add_argument("--judge-output")

    run = sub.add_parser("run")
    common(run)
    run.add_argument("--max-usd")
    run.add_argument("--out")
    run.add_argument("--transport")
    run.add_argument("--estimate-only", action="store_true")
    run.add_argument("--json", action="store_true")

    help_estimate = sub.add_parser("help-estimate")
    common(help_estimate)
    return parser


def apply_min_passes(args):
    if getattr(args, "min_passes", None) is None:
        args.min_passes = args.runs


def cmd_estimate(args):
    apply_min_passes(args)
    bundle = assemble(args)
    payload = bundle["estimate"]
    if args.json:
        print(json.dumps(payload, sort_keys=True))
    else:
        print(payload["sentence"])
    return 0


def cmd_allow(args):
    try:
        spent = int(args.spent_micro)
        upcoming = int(args.next_micro)
    except ValueError as exc:
        raise Fail("spent and next must be integer micro-dollars", 2) from exc
    if spent < 0 or upcoming < 0:
        raise Fail("spent and next cannot be negative", 2)
    cap = usd_to_micro(args.max_usd)
    if spent + upcoming > cap:
        print(
            "behaviour-cost: stopping: the next call (%s) would exceed --max-usd %s (spent %s)."
            % (micro_to_display(upcoming), micro_to_display(cap), micro_to_display(spent)),
            file=sys.stderr,
        )
        return 3
    print("allow")
    return 0


def cmd_grade(args):
    # One file, not the directory. A saved response sitting beside the
    # scenario is not itself a scenario.
    scenario = parse_scenario(args.scenario)
    response = load_json(args.response, "response")
    if scenario["grade"]["method"] == "judge":
        if not args.judge_output:
            raise Fail("a judge scenario needs --judge-output (the grader does not call the API)", 2)
        judge_text = Path(args.judge_output).read_text(encoding="utf-8")
        graded = grade_judge(scenario, response, judge_text)
    else:
        graded = grade_deterministic(scenario, response)
    print(json.dumps(graded, sort_keys=True))
    if graded["status"] == "pass":
        return 0
    if graded["status"] == "fail":
        return 1
    return 5


def cmd_run(args):
    apply_min_passes(args)
    if args.max_output_tokens < 1:
        raise Fail("--max-output-tokens must be at least 1", 2)
    bundle = assemble(args)
    if args.estimate_only:
        if args.json:
            print(json.dumps(bundle["estimate"], sort_keys=True))
        else:
            print(bundle["estimate"]["sentence"])
        return 0
    # Refuse a key that was pasted onto the command line before any call.
    raw = os.environ.get(KEY_ENV) or ""
    if len(raw) >= 8 and any(raw in arg for arg in sys.argv):
        raise Fail(
            "refusing to run: an argument contains the API key value. "
            "Pass it only via %s. No API call was made." % KEY_ENV,
            2,
        )
    return run_trials(bundle, args)


def main(argv):
    parser = build_parser()
    if len(argv) < 2 or argv[1] in ("-h", "--help"):
        print("usage: behaviour_test.py estimate|allow|grade|run|help-estimate", file=sys.stderr)
        return 2
    args = parser.parse_args(argv[1:])
    if args.cmd == "estimate":
        return cmd_estimate(args)
    if args.cmd == "allow":
        return cmd_allow(args)
    if args.cmd == "grade":
        return cmd_grade(args)
    if args.cmd == "run":
        return cmd_run(args)
    if args.cmd == "help-estimate":
        apply_min_passes(args)
        bundle = assemble(args)
        print(bundle["estimate"]["sentence"])
        return 0
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv))
    except Fail as exc:
        print("behaviour-test: %s" % exc, file=sys.stderr)
        sys.exit(exc.code)
    except BrokenPipeError:
        sys.exit(0)
    except Exception:
        # Last-resort path. The key, if already popped into a KeyBox, is not
        # part of this frame. Still scrub the environment value if a caller
        # left it there.
        text = traceback.format_exc()
        leftover = os.environ.get(KEY_ENV) or ""
        if leftover:
            text = text.replace(leftover, "[redacted]")
        sys.stderr.write(text)
        sys.exit(1)
