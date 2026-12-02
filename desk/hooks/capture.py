"""desk/hooks/capture.py — the capture hook's logic (issue #1755).

Run by capture.sh (registered as .claude/hooks/human-queue-capture.sh, a
PreToolUse hook with matcher AskUserQuestion). desk/docs/capture-hook.md
is the contract; this docstring is the summary.

  stdin   the hook input: {"session_id", "cwd", "tool_name",
          "tool_input": {"questions": [{"question", "header", "options":
          [{"label", "description"}], "multiSelect"}]}, ...}
  stdout  nothing (the menu renders), or one JSON object that denies the call
          with a reason (the shape worktree-guard.sh uses)
  stderr  at most one line, prefixed "human-queue-capture: ", and only when
          the hook could not do its job
  exit    0, always: the hook never blocks a thread because of its own failure

Flow:
  1. Find the store's URL (environment, then an owner-only config file, then
     a literal export line in a shell profile) and run
     `human-queue.sh control-status --json`.
  2. No live desk (no control session, or its last tick is older than the
     bound): allow. Nothing is queued.
  3. Live desk: one `human-queue.sh add --kind decision` per question, with
     the asking session as the return address. The desk's own session is
     allowed; any other session is denied with the receipt instruction.
     A call that contains a question an active standing order already
     answers is not queued: the question-tool guard denies that call, and
     a deny does not stop this hook, so the skip is here.
     In the desk's own session, a question in the desk's set format
     (`1. [D-43] ...`) re-renders an item already queued and is not added
     again (issue #1779).

Every failure (no URL, no CLI, a non-zero CLI exit, a timeout, malformed
input, an internal error) allows the menu with one warning line. Neither the
URL nor raw CLI output nor exception text is ever printed.

Python 3.9 compatible (macOS /usr/bin/python3).
"""

import hashlib
import json
import os
import re
import signal
import stat
import subprocess
import sys
import time
import unicodedata

PREFIX = "human-queue-capture: "
TAIL = "; the menu renders in this thread"

# The live-desk bound: a control session whose last tick is at most this many
# minutes old is a live desk. desk/policy.json may override it with
# live_desk_max_tick_age_min (1 to 1440). 15 minutes is three missed ticks at
# the desk's default five-minute cadence (issue #1779).
DEFAULT_LIVE_MINUTES = 15
POLICY_KEY = "live_desk_max_tick_age_min"

# desk/policy.json: the desk's defaults, which conversation at the desk
# overrides (issue #1783). This module is the one parser: the hook reads the
# live-desk bound from it, and desk-tick.sh and desk-policy.sh import it for
# the rest. A missing file is the defaults; an unreadable file, one that is
# not a JSON object, or one with any invalid value is the defaults too, with
# one warning naming the first problem. Keys it does not know are ignored, so
# a later increment can add one without breaking an older reader.
POLICY_DEFAULTS = (
    ("tick_cadence_min", 5),
    ("interrupt_rule", "everything"),
    ("eod_time", "17:30"),
    ("set_size", 4),
    (POLICY_KEY, DEFAULT_LIVE_MINUTES),
    # Derived impact (issue #1760): an item is on the critical path when its
    # issue ranks in the top N of /pm's backlog (a ranking under a day old),
    # or when at least this many open issues depend on it, directly or down a
    # chain, so the head of a three-issue chain qualifies at the default.
    ("critical_path_rank_top_n", 3),
    ("critical_path_min_dependents", 2),
)
INTERRUPT_RULES = ("everything", "away")
# HH:MM on a 24-hour clock, in the desk's calendar (America/New_York). \Z, not
# $: `$` also matches before a final newline, which would pass "17:30\n".
EOD_RE = re.compile(r"^(?:[01][0-9]|2[0-3]):[0-5][0-9]\Z")

# Time bounds. The registered hook timeout is 15 s (global-settings.json); the
# hook gives up at 12 s so it can still say why. A CLI call that cannot reach
# the store exits 7 within two seconds by contract; 6 s also covers the SQL.
TOTAL_BUDGET_S = 12.0
CALL_TIMEOUT_S = 6.0
GIT_TIMEOUT_S = 2.0

# Store limits (desk/docs/items.md). Capped in UTF-8 bytes, so they hold
# whether the CLI counts characters or, in the C locale, bytes.
MAX_QUESTION = 500
MAX_OPTION = 500
MAX_OPTIONS = 26
MAX_CONTEXT_TOTAL = 600
MAX_KEY = 200

PROFILES = (".zprofile", ".zshenv", ".zshrc", ".bash_profile", ".bashrc", ".profile")
CONFIG_FILE = os.path.join("human-queue", "database_url")

ID_RE = re.compile(r"^D-[1-9][0-9]*$")
# How /desk renders a queued Decision in a set: its number, then its id in
# brackets (desk/skill/decisions.md). In the control session such a question
# is the item itself, shown again, so it must not become a new Decision: that
# copy would be reported by the next tick and shown again, without end.
RERENDER_RE = re.compile(r"^[1-9][0-9]?\. \[D-[1-9][0-9]*\] ")
REPO_RE = re.compile(r"^[^/\s]+/[^/\s]+$")
ASSIGN_RE = re.compile(r"^\s*(?:export\s+)?HUMAN_QUEUE_DATABASE_URL=(.*)$")
# The three literal forms of an assignment's value, each optionally followed
# by `;` and a comment. Anything else (an expansion, a substitution, a
# backslash escape, a pipeline) is refused, never evaluated.
LITERAL_RES = (
    re.compile(r"^'([^']*)'\s*;?\s*(?:#.*)?$"),
    re.compile(r'^"([^"$`\\]*)"\s*;?\s*(?:#.*)?$'),
    re.compile(r"^([^\s'\"`$\\;&|<>(){}]+)\s*;?\s*(?:#.*)?$"),
)

HOOK_DIR = os.path.dirname(os.path.realpath(__file__))
DESK_DIR = os.path.dirname(HOOK_DIR)


class FailOpen(Exception):
    """A one-line, secret-free reason the hook could not do its job."""


class Hook(object):
    def __init__(self, started):
        self.deadline = started + TOTAL_BUDGET_S
        # A problem that does not stop the hook (an ignored config file, a bad
        # policy value). Printed only when nothing else is, so stderr never
        # carries more than one line.
        self.note = ""

    def remember(self, note):
        if not self.note:
            self.note = note


# --- text shaping ------------------------------------------------------------

def cap_bytes(text, limit):
    """TEXT cut to at most LIMIT UTF-8 bytes, marked with an ellipsis."""
    raw = text.encode("utf-8")
    if len(raw) <= limit:
        return text
    cut = raw[: limit - 3].decode("utf-8", "ignore").rstrip()
    return cut + "…"


def one_line(value, limit):
    """VALUE as one line the store accepts: runs of whitespace become one
    space, other control characters are dropped, at most LIMIT bytes."""
    if not isinstance(value, str):
        return ""
    kept = "".join(ch for ch in value if ch.isspace() or unicodedata.category(ch) != "Cc")
    return cap_bytes(" ".join(kept.split()), limit)


def item_key(value):
    """VALUE as a --key of at most MAX_KEY bytes. A longer one keeps its start
    and ends in a short hash of the whole value, so two long branch names that
    share a prefix stay two keys (a plain cut would make them one, and add's
    dedupe would merge their questions into one item)."""
    whole = one_line(value, 1 << 30)
    raw = whole.encode("utf-8")
    if len(raw) <= MAX_KEY:
        return whole
    digest = hashlib.sha256(raw).hexdigest()[:12]
    return cap_bytes(whole, MAX_KEY - len(digest) - 1) + "~" + digest


def is_recommended(label):
    return label.lower().endswith("(recommended)")


class Question(object):
    def __init__(self, text, options, default, context):
        self.text = text
        self.options = options
        self.default = default
        self.context = context


def shape_question(raw, n):
    if not isinstance(raw, dict):
        raise FailOpen("question %d is not an object" % n)
    text = one_line(raw.get("question"), MAX_QUESTION)
    if not text:
        raise FailOpen("question %d has no text" % n)

    options = []
    descriptions = []
    raw_options = raw.get("options")
    if not isinstance(raw_options, list):
        raw_options = []
    for opt in raw_options:
        if isinstance(opt, dict):
            label = one_line(opt.get("label"), MAX_OPTION)
            desc = one_line(opt.get("description"), MAX_CONTEXT_TOTAL)
        else:
            label = one_line(opt, MAX_OPTION)
            desc = ""
        # The store answers options by letter, so they must be distinct.
        if not label or label in options or len(options) >= MAX_OPTIONS:
            continue
        options.append(label)
        if desc:
            descriptions.append("%s: %s" % (label, desc))

    default = None
    for label in options:
        if is_recommended(label):
            default = label
            break
    if default is None and options:
        # ask-menu.md puts the recommended option first.
        default = options[0]

    context = []
    header = one_line(raw.get("header"), 100)
    if header:
        context.append("Header: " + header)
    if raw.get("multiSelect") is True:
        context.append("More than one option may be chosen.")
    if descriptions:
        used = sum(len(c.encode("utf-8")) for c in context)
        room = MAX_CONTEXT_TOTAL - used
        if room >= 40:
            context.append(cap_bytes("Options: " + "; ".join(descriptions), room))
    return Question(text, options, default, context)


# --- the store's URL (AC 4.3a) -----------------------------------------------

def literal_value(rhs):
    """The value of a shell assignment's right-hand side when it is a plain
    literal, else None. Nothing is ever expanded or run."""
    rhs = rhs.strip()
    for pattern in LITERAL_RES:
        m = pattern.match(rhs)
        if m:
            return m.group(1)
    return None


def url_from_config(hook):
    base = os.environ.get("XDG_CONFIG_HOME") or os.path.join(os.path.expanduser("~"), ".config")
    path = os.path.join(base, CONFIG_FILE)
    try:
        st = os.stat(path)
    except OSError:
        return None
    shown = path.replace(os.path.expanduser("~"), "~", 1)
    if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or st.st_mode & 0o077:
        hook.remember("%s is ignored: it must be a file you own with mode 600" % shown)
        return None
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            lines = fh.read(65536).splitlines()
    except OSError:
        hook.remember("%s is not readable" % shown)
        return None
    for line in lines:
        line = line.strip()
        if line and not line.startswith("#"):
            return line
    return None


def url_from_profiles(hook):
    home = os.path.expanduser("~")
    for name in PROFILES:
        path = os.path.join(home, name)
        try:
            with open(path, encoding="utf-8", errors="replace") as fh:
                text = fh.read(1048576)
        except OSError:
            continue
        last = None
        for line in text.splitlines():
            m = ASSIGN_RE.match(line)
            if m:
                last = m.group(1)
        if last is None:
            continue
        # The shell keeps the last assignment, so only that one counts.
        value = literal_value(last)
        if value:
            return value
        hook.remember("~/%s sets HUMAN_QUEUE_DATABASE_URL to something other than a literal; it is not run" % name)
        return None
    return None


def resolve_url(hook):
    value = os.environ.get("HUMAN_QUEUE_DATABASE_URL", "")
    if value.strip():
        return value
    value = url_from_config(hook) or url_from_profiles(hook)
    if value:
        return value
    if hook.note:
        raise FailOpen(hook.note)
    raise FailOpen("HUMAN_QUEUE_DATABASE_URL is not in the environment, "
                   "~/.config/human-queue/database_url, or a shell profile")


# --- the account's queue (issue #2183) ---------------------------------------
#
# Mirrors desk/bin/lib/bindings.sh exactly: same registry file, same row
# format, same config-dir normalization, same validity rules. The bash suite
# asserts the two agree on one fixture. Lookup is lexical by design (no symlink
# resolution, no case folding): an alias spelling is unbound, so it fails closed.

BINDINGS_FILE = os.path.join("human-queue", "bindings.tsv")
NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}\Z")
SCHEMA_RE = re.compile(r"^[a-z_][a-z0-9_]{0,62}\Z")
# HUMAN_QUEUE_SCHEMA is honored by the desk only for a throwaway test schema.
TEST_SCHEMA_RE = re.compile(r"^hq_test_[a-z0-9_]{0,55}\Z")
# The binding name a test schema may carry (issue #2184): hq_test_ names only.
TEST_BINDING_RE = re.compile(r"^hq_test_[A-Za-z0-9._-]{0,56}\Z")


def valid_schema(value):
    return bool(SCHEMA_RE.match(value)) and not value.startswith("pg_")


def config_dir():
    """The resolved config directory: CLAUDE_CONFIG_DIR when non-empty, else
    $HOME/.claude; ~ expanded, absolute, no trailing slashes."""
    home = os.environ.get("HOME") or ""
    d = os.environ.get("CLAUDE_CONFIG_DIR") or ""
    if not d:
        if not home:
            raise FailOpen("cannot find this account's queue: neither CLAUDE_CONFIG_DIR nor HOME is set")
        d = home + "/.claude"
    if d == "~":
        d = home
    elif d.startswith("~/"):
        d = home + d[1:]
    if not d.startswith("/"):
        d = logical_cwd() + "/" + d
    while len(d) > 1 and d.endswith("/"):
        d = d[:-1]
    return d


def logical_cwd():
    """The working directory as the shell sees it ($PWD, symlinks kept), so a
    relative CLAUDE_CONFIG_DIR resolves to the same path bindings.sh uses.
    Falls back to the physical cwd when $PWD does not name it."""
    pwd = os.environ.get("PWD") or ""
    if pwd.startswith("/") and os.path.isdir(pwd):
        try:
            if os.path.samefile(pwd, "."):
                return pwd
        except OSError:
            pass
    return os.getcwd()


def bindings_path():
    override = os.environ.get("HUMAN_QUEUE_BINDINGS_FILE")
    if override:
        return override
    # Mirrors bindings.sh: ${XDG_CONFIG_HOME:-${HOME:-}/.config}. An unset HOME
    # is an empty prefix there, not the passwd home.
    base = os.environ.get("XDG_CONFIG_HOME") or ((os.environ.get("HOME") or "") + "/.config")
    return os.path.join(base, BINDINGS_FILE)


def lookup_binding(directory):
    """(name, schema) bound to DIRECTORY, or None when unbound. A malformed
    registry, or a directory listed twice, raises FailOpen (fail closed)."""
    path = bindings_path()
    # Check the file type before opening: open() on a FIFO with no writer
    # blocks, and the hook would hang instead of failing open.
    try:
        mode = os.stat(path).st_mode
    except FileNotFoundError:
        return None
    except OSError:
        raise FailOpen("the queue bindings file is not readable")
    if not stat.S_ISREG(mode):
        raise FailOpen("the queue bindings file is not a readable regular file")
    try:
        # surrogateescape: a path row with non-UTF-8 bytes must not raise and
        # fail open for every account in the registry. bindings.sh compares
        # the same bytes, so the match stays byte-exact on both sides.
        fh = open(path, encoding="utf-8", errors="surrogateescape", newline="")
    except FileNotFoundError:
        return None
    except OSError:
        raise FailOpen("the queue bindings file is not readable")
    found = None
    count = 0
    with fh:
        for raw in fh:
            line = raw[:-1] if raw.endswith("\n") else raw
            if not line or line.startswith("#"):
                continue
            parts = line.split("\t")
            if len(parts) != 3 or not parts[0].startswith("/"):
                raise FailOpen("the queue bindings file has a malformed row")
            dir_, name, schema = parts
            if not NAME_RE.match(name) or not valid_schema(schema):
                raise FailOpen("the queue bindings file has a row with an invalid name or queue")
            if dir_ == directory:
                count += 1
                found = (name, schema)
    if count > 1:
        raise FailOpen("the queue bindings file lists this account more than once")
    return found


def test_binding():
    """The binding name a test schema may carry (issue #2184): HUMAN_QUEUE_BINDING
    only when it starts with hq_test_, else "" (an unnamed call). A real
    account's name never comes from the environment, so the test seam cannot
    name one."""
    name = os.environ.get("HUMAN_QUEUE_BINDING", "")
    if TEST_BINDING_RE.match(name) and NAME_RE.match(name):
        return name
    return ""


def queue_for_this_account():
    """(schema, name) for this hook call. HUMAN_QUEUE_SCHEMA counts only when it
    names a throwaway test schema; anything else is ignored. Unbound raises
    FailOpen naming the bind command, so the menu renders and nothing is queued.
    NAME is the account's binding name, which the queue checks against its
    owner (issue #2184); "" for an unnamed test call."""
    test = os.environ.get("HUMAN_QUEUE_SCHEMA", "")
    if TEST_SCHEMA_RE.match(test) and valid_schema(test):
        return test, test_binding()
    directory = config_dir()
    bound = lookup_binding(directory)
    if bound is None:
        desk_cli = os.path.join(DESK_DIR, "bin", "desk-cli.sh")
        raise FailOpen("this account has no queue; bind it with %s bind --name <name> --schema <schema>"
                       % desk_cli)
    name, schema = bound
    return schema, name


# --- running things ----------------------------------------------------------

def run_bounded(hook, argv, env, cap, what):
    """(status, stdout, first stderr line) of ARGV, killed with its whole
    process group past CAP seconds or the hook's deadline."""
    remaining = hook.deadline - time.monotonic()
    if remaining < 0.5:
        raise FailOpen("ran out of time before %s" % what)
    timeout = min(cap, remaining)
    try:
        proc = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, env=env, start_new_session=True)
    except OSError:
        raise FailOpen("could not start %s" % what)
    try:
        out, err = proc.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except OSError:
            pass
        proc.communicate()
        raise FailOpen("%s took longer than %.0f s" % (what, timeout))
    err_lines = [ln.strip() for ln in err.decode("utf-8", "replace").splitlines() if ln.strip()]
    first = one_line(err_lines[0], 200) if err_lines else ""
    return proc.returncode, out.decode("utf-8", "replace"), first


def bash_path():
    for candidate in os.environ.get("PATH", "").split(os.pathsep) + ["/bin", "/usr/bin"]:
        path = os.path.join(candidate or ".", "bash")
        if os.path.isfile(path) and os.access(path, os.X_OK):
            return path
    raise FailOpen("bash is not installed")


class Store(object):
    def __init__(self, hook, cli, env):
        self.hook = hook
        self.argv = [bash_path(), cli]
        self.env = env

    def call(self, args, what):
        rc, out, err = run_bounded(self.hook, self.argv + args, self.env, CALL_TIMEOUT_S, what)
        if rc == 0:
            return out
        if rc == 7:
            reason = "the store is unreachable"
        elif rc == 5:
            reason = "it looks like it holds a secret, so it was not stored"
        elif rc == 4:
            reason = "the CLI refused it"
        else:
            reason = "the CLI failed"
        detail = (": " + err) if err else ""
        raise FailOpen("%s: %s (human-queue.sh exit %d%s)" % (what, reason, rc, detail))


def resolve_cli():
    cli = os.environ.get("HUMAN_QUEUE_CLI") or os.path.join(DESK_DIR, "bin", "human-queue.sh")
    if not os.path.isfile(cli):
        raise FailOpen("human-queue.sh not found at %s" % cli)
    return cli


def policy_path():
    return os.environ.get("HUMAN_QUEUE_POLICY") or os.path.join(DESK_DIR, "policy.json")


def _whole(value, low, high):
    """VALUE is a JSON whole number from LOW to HIGH (true and false are not)."""
    return not isinstance(value, bool) and isinstance(value, int) and low <= value <= high


def policy_problem(data):
    """The first invalid value in a parsed policy object, as a phrase, else None."""
    checks = (
        ("tick_cadence_min", lambda v: _whole(v, 1, 60),
         "a whole number of minutes from 1 to 60"),
        ("interrupt_rule", lambda v: v in INTERRUPT_RULES,
         "everything or away"),
        ("eod_time", lambda v: isinstance(v, str) and EOD_RE.match(v) is not None,
         'a 24-hour time such as "17:30"'),
        ("set_size", lambda v: _whole(v, 1, 4),
         "a whole number from 1 to 4 (four questions is the menu tool's limit)"),
        (POLICY_KEY, lambda v: _whole(v, 1, 1440),
         "a whole number of minutes from 1 to 1440"),
        ("critical_path_rank_top_n", lambda v: _whole(v, 1, 100),
         "a whole number from 1 to 100"),
        ("critical_path_min_dependents", lambda v: _whole(v, 1, 100),
         "a whole number from 1 to 100"),
    )
    for key, valid, wanted in checks:
        if key in data and not valid(data[key]):
            return "%s must be %s" % (key, wanted)
    cadence = data.get("tick_cadence_min", POLICY_DEFAULTS[0][1])
    bound = data.get(POLICY_KEY, DEFAULT_LIVE_MINUTES)
    if cadence >= bound:
        return ("tick_cadence_min must be shorter than %s, or the desk goes stale between ticks"
                % POLICY_KEY)
    return None


def load_policy():
    """(policy, warning): the effective policy as a dict holding every key of
    POLICY_DEFAULTS, and one warning phrase or None. Never raises."""
    defaults = dict(POLICY_DEFAULTS)
    path = policy_path()
    name = os.path.basename(path)
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
    except FileNotFoundError:
        return defaults, None
    except (OSError, ValueError, RecursionError):
        # RecursionError: json.load on deeply nested input, which is no
        # policy either; it must not escape load_policy's never-raises promise.
        return defaults, "%s is unreadable or not valid JSON; using the defaults" % name
    if not isinstance(data, dict):
        return defaults, "%s is not a JSON object; using the defaults" % name
    problem = policy_problem(data)
    if problem:
        return defaults, "%s: %s; using the defaults" % (name, problem)
    policy = dict(defaults)
    for key in defaults:
        if key in data:
            policy[key] = data[key]
    return policy, None


def policy_minutes(hook):
    """The live-desk bound in minutes; a policy warning goes to HOOK."""
    policy, warning = load_policy()
    if warning:
        hook.remember(warning)
    return policy[POLICY_KEY]


def live_control_session(hook, store):
    """The registered control session when the desk is live, else None."""
    out = store.call(["control-status", "--json"], "control-status")
    try:
        status = json.loads(out.strip().splitlines()[-1])
    except (ValueError, IndexError):
        raise FailOpen("control-status printed something other than JSON")
    if not isinstance(status, dict):
        raise FailOpen("control-status printed something other than a JSON object")
    session = status.get("session")
    age = status.get("tick_age_seconds")
    if not isinstance(session, str) or not session:
        return None
    if isinstance(age, bool) or not isinstance(age, int):
        return None
    if age > policy_minutes(hook) * 60:
        return None
    return session


def git_env():
    """The hook's environment without the store's URL: only human-queue.sh
    needs the credential, so no other child inherits it, even when the
    asking session exported it (the store's lib/db.sh drops it the same way)."""
    env = dict(os.environ)
    env.pop("HUMAN_QUEUE_DATABASE_URL", None)
    return env


def git_out(hook, cwd, args):
    try:
        rc, out, _ = run_bounded(hook, ["git", "-C", cwd] + args, git_env(), GIT_TIMEOUT_S, "git")
    except FailOpen:
        return ""
    return out.strip() if rc == 0 else ""


def repo_and_key(hook, cwd, session):
    """--repo and --key for the asking thread. The key is what the question
    belongs to: the issue its branch names, else the branch, else (on main or
    a detached HEAD) the session, so unrelated threads never share an item."""
    if not isinstance(cwd, str) or not os.path.isdir(cwd):
        cwd = os.getcwd()
    repo = ""
    origin = git_out(hook, cwd, ["remote", "get-url", "origin"])
    m = re.search(r"[:/]([^/:\s]+)/([^/\s]+?)(?:\.git)?/?$", origin)
    if m:
        repo = "%s/%s" % (m.group(1), m.group(2))
    if not REPO_RE.match(repo) or len(repo) > 200:
        top = git_out(hook, cwd, ["rev-parse", "--show-toplevel"]) or cwd
        name = re.sub(r"[\s/]+", "-", os.path.basename(top.rstrip("/"))) or "unknown"
        repo = cap_bytes("local/" + name, 200)

    branch = git_out(hook, cwd, ["branch", "--show-current"])
    m = re.match(r"^(?:codex/)?issue-([0-9]+)(?:-|$)", branch)
    if m:
        key = "issue-" + m.group(1)
    elif branch and branch not in ("main", "master"):
        key = item_key("branch:" + branch)
    else:
        key = item_key("session:" + session)
    return repo, key


def standing_order_answers(cwd, question):
    """True only when standing-orders.sh match exits 0 for this question.

    The guard hook denies the tool call on that same exit. Both hooks run,
    and a deny does not stop this one, so a hit here means the call is not
    queued. Any other outcome (missing script, timeout, exit other than 0)
    is not a hit: the question is still queued.
    """
    script = os.environ.get("STANDING_ORDERS_SH")
    if not script:
        script = os.path.normpath(os.path.join(
            HOOK_DIR, "..", "..", ".claude", "scripts", "standing-orders.sh"))
    if not os.path.isfile(script) or not os.access(script, os.X_OK):
        return False
    argv = [script, "match", "--question", question]
    if isinstance(cwd, str) and cwd and os.path.isdir(cwd):
        argv.extend(["--cwd", cwd])
    try:
        proc = subprocess.run(
            argv,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            env=git_env(),
            timeout=3,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return False
    return proc.returncode == 0


def add_question(store, n, repo, key, session, q):
    args = ["add", "--kind", "decision", "--repo", repo, "--key", key,
            "--question", q.text, "--session", session]
    for line in q.context:
        args += ["--context", line]
    for label in q.options:
        args += ["--option", label]
    if q.default:
        args += ["--default", q.default]
    out = store.call(args, "question %d" % n)
    item = out.strip()
    if not ID_RE.match(item):
        raise FailOpen("question %d: add printed no item id" % n)
    return item


def deny(ids):
    if len(ids) == 1:
        reason = ("Queued as {0}. Print exactly: question {0} sent to human queue. "
                  "Then proceed on your recommended default or park and wait for a wake-up. "
                  "If you park, first arm the phone push: "
                  "~/.claude/skills-worktree/.claude/scripts/phone-push-wait.sh arm {0} "
                  "--thread <name> --question '<one line>' and follow what it prints.").format(ids[0])
    else:
        joined = ", ".join(ids)
        reason = ("Queued as {0}. Print exactly: questions {0} sent to human queue. "
                  "Then proceed on your recommended defaults or park and wait for a wake-up. "
                  "If you park, first arm the phone push for each id: "
                  "~/.claude/skills-worktree/.claude/scripts/phone-push-wait.sh arm <id> "
                  "--thread <name> --question '<one line>' and follow what it prints.").format(joined)
    return {
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "deny",
            "permissionDecisionReason": reason,
        }
    }


def run(hook, raw):
    try:
        data = json.loads(raw)
    except ValueError:
        raise FailOpen("the hook input is not JSON")
    if not isinstance(data, dict):
        raise FailOpen("the hook input is not a JSON object")
    # Defense in depth: the matcher is AskUserQuestion, but a widened matcher
    # or a direct run must never queue anything else.
    if data.get("tool_name") != "AskUserQuestion":
        return None
    session = data.get("session_id")
    if not isinstance(session, str) or not session.strip():
        raise FailOpen("the hook input has no session_id")
    tool_input = data.get("tool_input")
    raw_questions = tool_input.get("questions") if isinstance(tool_input, dict) else None
    if not isinstance(raw_questions, list) or not raw_questions:
        raise FailOpen("the hook input has no questions")

    # Unbound accounts stop here: no URL, no store call, nothing queued.
    schema, binding = queue_for_this_account()

    cli = resolve_cli()
    env = dict(os.environ)
    env["HUMAN_QUEUE_DATABASE_URL"] = resolve_url(hook)
    env["HUMAN_QUEUE_SCHEMA"] = schema
    # The queue refuses this call unless the name matches its owner (issue #2184).
    env["HUMAN_QUEUE_BINDING"] = binding
    store = Store(hook, cli, env)

    control = live_control_session(hook, store)
    if control is None:
        return None

    questions = [shape_question(q, n) for n, q in enumerate(raw_questions, 1)]
    if session == control:
        questions = [q for q in questions if not RERENDER_RE.match(q.text)]
        if not questions:
            # The desk showing queued items: the menu renders, nothing is added.
            return None
    # One answered question means the guard denies the whole call. Queue
    # nothing from it, including the questions the order does not answer:
    # those are asked again on their own.
    cwd = data.get("cwd")
    for q in questions:
        if standing_order_answers(cwd, q.text):
            return None
    repo, key = repo_and_key(hook, data.get("cwd"), session)
    ids = []
    for n, q in enumerate(questions, 1):
        try:
            item = add_question(store, n, repo, key, session, q)
        except FailOpen as exc:
            if ids:
                raise FailOpen("%s (already queued: %s)" % (exc, ", ".join(ids)))
            raise
        if item not in ids:
            ids.append(item)

    if session == control:
        # The desk's own session: its menu renders, and the item exists.
        return None
    return deny(ids)


def warn(message):
    line = " ".join(str(message).split())
    sys.stderr.write(PREFIX + line + TAIL + "\n")


def main():
    hook = Hook(time.monotonic())
    try:
        raw = sys.stdin.read()
        decision = run(hook, raw)
    except FailOpen as exc:
        warn(exc)
        return 0
    except Exception as exc:  # the hook must never block on its own bug
        warn("internal error (%s)" % type(exc).__name__)
        return 0
    if decision is not None:
        sys.stdout.write(json.dumps(decision) + "\n")
    if hook.note:
        sys.stderr.write(PREFIX + " ".join(hook.note.split()) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
