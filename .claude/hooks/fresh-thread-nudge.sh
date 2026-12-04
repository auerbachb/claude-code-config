#!/usr/bin/env bash
# fresh-thread-nudge.sh — one advisory when a merged thread starts a new issue
#                         (issue #2605)
#
# PURPOSE
#   UserPromptSubmit hook. After this thread's last issue has merged, the
#   next prompt that starts an unrelated issue gets one additionalContext
#   notice telling the agent to print a single fresh-thread line and then
#   continue. /pm and /subagent mark the thread as orchestration and print
#   nothing, including on later prompts in that same thread.
#
#   The notice never blocks the prompt. A second start does not repeat it.
#
# EXIT STATUS
#   Always 0. Stdout is {} or one UserPromptSubmit additionalContext object.

set -uo pipefail

INPUT=$(cat 2>/dev/null || true)

emit_empty() {
  printf '%s\n' '{}'
  exit 0
}

command -v jq >/dev/null 2>&1 || emit_empty
command -v python3 >/dev/null 2>&1 || emit_empty

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)" || emit_empty
BOUNDARY=""
for candidate in \
  "${HOME:+$HOME/.claude/skills-worktree/.claude/scripts/thread-boundary.sh}" \
  "${HOME:+$HOME/.claude/scripts/thread-boundary.sh}" \
  "$SCRIPT_DIR/../scripts/thread-boundary.sh"; do
  if [[ -n "$candidate" && -x "$candidate" ]]; then
    BOUNDARY="$candidate"
    break
  fi
done
[[ -n "$BOUNDARY" ]] || emit_empty

PARSED=$(printf '%s' "$INPUT" | python3 -c '
import json, os, re, sys

try:
    data = json.load(sys.stdin)
except Exception:
    data = {}
if not isinstance(data, dict):
    data = {}

prompt = data.get("prompt") or data.get("message") or ""
if not isinstance(prompt, str):
    prompt = ""
session = data.get("session_id") or os.environ.get("CLAUDE_SESSION_ID") or ""
if not isinstance(session, str):
    session = ""

expanded = re.compile(
    r"\A\s*(?:<command-message>[^<]*</command-message>\s*)?"
    r"<command-name>\s*/?([^<\s]+)\s*</command-name>([\s\S]*)",
    re.IGNORECASE,
)
raw = re.compile(r"\A\s*/([A-Za-z0-9][A-Za-z0-9._:-]*)\b([\s\S]*)")
match = expanded.match(prompt) or raw.match(prompt)
name = ""
rest = prompt
if match:
    name = match.group(1).strip().lower()
    if ":" in name:
        name = name.split(":", 1)[1]
    rest = match.group(2) or ""

action = "none"
issue = ""
if name in ("pm", "subagent"):
    action = "orchestration"
elif name == "start-issue":
    # Expanded prompts wrap the argument in <command-args>. The tag text is
    # not a description and must not hide a leading issue number (issue #2663).
    wrapped = re.fullmatch(
        r"\s*<command-args>([\s\S]*)</command-args>\s*",
        rest,
        re.IGNORECASE,
    )
    if wrapped:
        rest = wrapped.group(1)
    number = re.match(r"\s*#?([1-9][0-9]*)\b", rest)
    if number:
        action = "advise"
        issue = number.group(1)
    elif rest.strip():
        action = "new"
else:
    patterned = re.search(
        r"(?i)(?<!n.t\s)(?:^|\b)(?:implement|start(?:\s+work\s+on)?|fix|pick up|work on)\b"
        r"[\s\S]{0,80}?\bissue\s*#?([1-9][0-9]*)\b",
        prompt,
    ) or re.search(
        r"(?i)(?<!n.t\s)(?:^|\b)(?:implement|start|fix|pick up|work on)\s+#([1-9][0-9]*)\b",
        prompt,
    )
    if patterned:
        action = "advise"
        issue = patterned.group(1)

sys.stdout.write(action + "\n" + issue + "\n" + session)
' 2>/dev/null) || emit_empty

action=$(printf '%s\n' "$PARSED" | sed -n '1p')
issue=$(printf '%s\n' "$PARSED" | sed -n '2p')
session=$(printf '%s\n' "$PARSED" | sed -n '3p')
[[ -n "$session" ]] || emit_empty

case "$action" in
  orchestration)
    "$BOUNDARY" note-orchestration --session "$session" >/dev/null 2>&1 || true
    emit_empty
    ;;
  advise)
    line=$("$BOUNDARY" advise --session "$session" --issue "$issue" 2>/dev/null) || line=""
    ;;
  new)
    line=$("$BOUNDARY" advise --session "$session" --new-work 2>/dev/null) || line=""
    ;;
  *)
    emit_empty
    ;;
esac

[[ -n "${line:-}" ]] || emit_empty

notice="Required one-time notice. Print this exact line to the user before other work. Decision-only silence does not apply. Do not ask, do not block, and do not print it again.

$line"

jq -n --arg msg "$notice" '{
  hookSpecificOutput: {
    hookEventName: "UserPromptSubmit",
    additionalContext: $msg
  }
}'
exit 0
