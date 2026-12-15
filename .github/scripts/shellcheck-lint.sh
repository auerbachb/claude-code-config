#!/usr/bin/env bash
# ShellCheck lint (shellcheck-lint.sh): run a pinned ShellCheck over the repo's shell and hold the
# findings to a committed, shrink-only baseline (issue #2809).
#
# === Why ===
#
# Most of this repo is shell, and many of those scripts are the guardrails
# themselves (merge gate, admin merge, authorship check). CI is the one layer
# every change passes through, so static analysis of shell belongs here.
# Findings that already existed when the lint landed are recorded in a
# baseline, so the first PR did not have to fix the whole repo; the baseline
# can only shrink, so the count goes one way.
#
# === CI wiring (the recorded choice) ===
#
# This file is a `*-lint.sh` in .github/scripts/, so run-doc-lints.sh
# auto-discovers it and it runs under the REQUIRED `rule-lint` check with no
# workflow edit and no branch-protection change. A separate job would have
# needed its own required-check entry in branch protection.
#
# === Scope ===
#
# Tracked files under .claude/scripts/, .claude/hooks/, .claude/git-hooks/,
# .github/scripts/ and desk/bin/ (recursive), plus the root setup*.sh files.
# A file is in scope when it ends in .sh or .bash, or has no extension and a
# sh/bash shebang. Dialect and source paths come from the repo-root
# .shellcheckrc.
#
# === Severity ===
#
# All severities (error, warning, info, style) are gated. The unquoted
# variable (SC2086) is an info finding, so a warning-only floor would miss the
# bug this gate exists for. The one repo-wide exclusion, SC2016, is in
# .shellcheckrc with its reason.
#
# === The baseline ===
#
# .github/shellcheck-baseline.tsv — one `path<TAB>SCcode<TAB>count` row per
# file and code, LC_ALL=C sorted; `#` lines are comments. Three checks:
#
#   1. New finding: a file/code count above its baseline row (or with no row)
#      fails. Fix the code; see CONTRIBUTING.md "Shellcheck baseline".
#   2. Stale row: a count BELOW its baseline row (a fixed finding, a deleted or
#      renamed file) fails too, so the baseline always shrinks to match. Run
#      `bash .github/scripts/shellcheck-lint.sh --update` and commit the file.
#   3. Growth: compared with the base branch's copy, no row may be added and no
#      count may rise. In a pull_request run the base is $GITHUB_BASE_REF,
#      fetched shallowly; locally it is origin/main when that ref exists. If the
#      base has no baseline file yet (the bootstrap PR) the check is skipped
#      with a notice. In CI, a base that cannot be read fails closed.
#
# The output always reports the baseline size and its change against the base,
# and appends it to $GITHUB_STEP_SUMMARY when set.
#
# === Pinned ShellCheck ===
#
# SHELLCHECK_VERSION below. A `shellcheck` on PATH is used only when it reports
# exactly that version; otherwise the official release archive for this OS and
# CPU is downloaded once into the user cache, its SHA-256 checked against the
# table below, and unpacked. A different version would report different
# findings, so a mismatch is never used.
#
# Usage:
#   bash .github/scripts/shellcheck-lint.sh            # check
#   bash .github/scripts/shellcheck-lint.sh --update   # shrink the baseline to
#                                                      # match (never grows it)
#   bash .github/scripts/shellcheck-lint.sh --help
#
# Environment (tests and local use):
#   SHELLCHECK_BIN               use this binary (its version must still match)
#   SHELLCHECK_LINT_ROOT         repo root to scan (default: this repo)
#   SHELLCHECK_LINT_BASE_FILE    path to the base branch's baseline; skips git.
#                                The literal `none` means "base has no baseline"
#   SHELLCHECK_LINT_JOBS         parallel shellcheck processes (default: CPUs)
#   SHELLCHECK_LINT_CACHE        download cache dir
#
# Exit codes: 0 pass; 1 findings or baseline violations; 2 usage error;
# 3 tooling failure (no pinned binary, shellcheck crashed, empty scope).

set -euo pipefail

SHELLCHECK_VERSION="0.11.0"
# SHA-256 of shellcheck-v${SHELLCHECK_VERSION}.<platform>.tar.xz from
# https://github.com/koalaman/shellcheck/releases
sha_for_platform() {
  case "$1" in
    linux.x86_64)   echo 8c3be12b05d5c177a04c29e3c78ce89ac86f1595681cab149b65b97c4e227198 ;;
    linux.aarch64)  echo 12b331c1d2db6b9eb13cfca64306b1b157a86eb69db83023e261eaa7e7c14588 ;;
    darwin.aarch64) echo 56affdd8de5527894dca6dc3d7e0a99a873b0f004d7aabc30ae407d3f48b0a79 ;;
    darwin.x86_64)  echo 3c89db4edcab7cf1c27bff178882e0f6f27f7afdf54e859fa041fca10febe4c6 ;;
    *) return 1 ;;
  esac
}

BASELINE_REL=".github/shellcheck-baseline.tsv"
SCOPE_DIRS=(.claude/scripts .claude/hooks .claude/git-hooks .github/scripts desk/bin)

MODE=check
while [ "$#" -gt 0 ]; do
  case "$1" in
    --update) MODE=update; shift ;;
    -h|--help)
      awk 'NR == 1 { next } /^#/ { print; n = 1; next } { exit } END { exit(n ? 0 : 1) }' "$0" ||
        { printf '%s: --help header extraction produced no output\n' "$0" >&2; exit 70; }
      exit 0
      ;;
    *) echo "::error::shellcheck-lint.sh: unknown argument: $1" >&2; exit 2 ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${SHELLCHECK_LINT_ROOT:-$(cd "$SCRIPT_DIR/../.." && pwd)}"
cd "$ROOT" || { echo "::error::shellcheck-lint.sh: cannot cd to $ROOT"; exit 3; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/shellcheck-lint.XXXXXX")"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

START_TS=$(date +%s)

tool_fail() { echo "::error::shellcheck-lint: $1"; exit 3; }

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    return 1
  fi
}

version_of() {
  "$1" --version 2>/dev/null | awk '/^version:/ {print $2; exit}'
}

resolve_shellcheck() {
  local cand v
  if [ -n "${SHELLCHECK_BIN:-}" ]; then
    v="$(version_of "$SHELLCHECK_BIN" || true)"
    [ "$v" = "$SHELLCHECK_VERSION" ] ||
      tool_fail "SHELLCHECK_BIN=$SHELLCHECK_BIN reports version '${v:-unknown}', pinned is $SHELLCHECK_VERSION"
    SC="$SHELLCHECK_BIN"
    return 0
  fi
  if cand="$(command -v shellcheck 2>/dev/null)"; then
    v="$(version_of "$cand" || true)"
    if [ "$v" = "$SHELLCHECK_VERSION" ]; then SC="$cand"; return 0; fi
  fi

  local os arch platform sha cache archive url got
  case "$(uname -s)" in
    Linux) os=linux ;; Darwin) os=darwin ;; *) tool_fail "unsupported OS $(uname -s); install shellcheck $SHELLCHECK_VERSION" ;;
  esac
  case "$(uname -m)" in
    x86_64|amd64) arch=x86_64 ;; arm64|aarch64) arch=aarch64 ;; *) tool_fail "unsupported CPU $(uname -m); install shellcheck $SHELLCHECK_VERSION" ;;
  esac
  platform="$os.$arch"
  sha="$(sha_for_platform "$platform")" || tool_fail "no pinned checksum for $platform"
  cache="${SHELLCHECK_LINT_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/claude-code-config/shellcheck}"
  SC="$cache/shellcheck-v$SHELLCHECK_VERSION/shellcheck"
  if [ -x "$SC" ] && [ "$(version_of "$SC" || true)" = "$SHELLCHECK_VERSION" ]; then return 0; fi

  mkdir -p "$cache" || tool_fail "cannot create cache dir $cache"
  archive="$WORK/shellcheck.tar.xz"
  url="https://github.com/koalaman/shellcheck/releases/download/v$SHELLCHECK_VERSION/shellcheck-v$SHELLCHECK_VERSION.$platform.tar.xz"
  echo "Downloading pinned shellcheck $SHELLCHECK_VERSION ($platform)"
  curl -fsSL --retry 3 -o "$archive" "$url" || tool_fail "download failed: $url"
  got="$(sha256_of "$archive")" || tool_fail "no sha256sum or shasum available to verify the download"
  [ "$got" = "$sha" ] || tool_fail "checksum mismatch for $url (got $got, want $sha)"
  tar -xJf "$archive" -C "$cache" || tool_fail "cannot unpack $archive"
  [ "$(version_of "$SC" || true)" = "$SHELLCHECK_VERSION" ] || tool_fail "unpacked binary at $SC is not version $SHELLCHECK_VERSION"
}

# --- discovery -------------------------------------------------------------
list_scope() {
  local f first
  {
    git ls-files -- "${SCOPE_DIRS[@]}"
    # :(glob) keeps `*` from crossing `/`: root setup*.sh files only.
    git ls-files -- ':(glob)setup*.sh'
  } | while IFS= read -r f; do
    [ -f "$f" ] || continue
    case "$(basename "$f")" in
      *.sh|*.bash) printf '%s\n' "$f" ;;
      *.*) ;;
      *)
        IFS= read -r first < "$f" || true
        [[ "$first" =~ ^#!.*(/|[[:space:]])(ba)?sh([[:space:]]|$) ]] && printf '%s\n' "$f"
        ;;
    esac
  done | LC_ALL=C sort -u
}

list_scope > "$WORK/files" || tool_fail "git ls-files failed (is $ROOT a git checkout?)"
NFILES=$(wc -l < "$WORK/files" | tr -d ' ')
[ "$NFILES" -gt 0 ] || tool_fail "discovery found no shell files — a scope path is broken"

resolve_shellcheck

# --- run -------------------------------------------------------------------
JOBS="${SHELLCHECK_LINT_JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)}"
mkdir -p "$WORK/out"
export SC WORK
# The shellcheck binary exits 0 (clean) or 1 (findings); anything else is a tool failure,
# recorded per batch so xargs' aggregate status cannot hide it.
# shellcheck disable=SC2016 # the inner script is single-quoted on purpose; bash -c expands it
xargs -0 -P "$JOBS" -n 25 bash -c '
  out="$(mktemp "$WORK/out/batch.XXXXXX")"
  rc=0
  "$SC" -f json1 -- "$@" > "$out" 2> "$out.err" || rc=$?
  if [ "$rc" -gt 1 ]; then printf "rc=%s files=%s\n" "$rc" "$*" >> "$WORK/failures"; fi
  exit 0
' _ < <(tr '\n' '\0' < "$WORK/files")

if [ -s "$WORK/failures" ]; then
  cat "$WORK/out"/*.err >&2 2>/dev/null || true
  tool_fail "shellcheck failed on: $(head -c 2000 "$WORK/failures")"
fi

cat "$WORK"/out/batch.?????? > "$WORK/all.json"
jq -s '[.[].comments[]]' "$WORK/all.json" > "$WORK/comments.json" ||
  tool_fail "shellcheck output is not valid JSON"
jq -r 'group_by(.file, .code)[] | "\(.[0].file)\tSC\(.[0].code)\t\(length)"' "$WORK/comments.json" |
  LC_ALL=C sort > "$WORK/current.tsv"

# --- baseline helpers -------------------------------------------------------
strip_comments() { grep -v -e '^#' -e '^[[:space:]]*$' "$1" 2>/dev/null || true; }
sum_counts() { awk -F'\t' '{s += $3} END {print s + 0}' "$1"; }

BASELINE="$ROOT/$BASELINE_REL"
if [ -f "$BASELINE" ]; then
  strip_comments "$BASELINE" | LC_ALL=C sort > "$WORK/baseline.tsv"
else
  : > "$WORK/baseline.tsv"
fi

if ! awk -F'\t' 'NF != 3 || $2 !~ /^SC[0-9]+$/ || $3 !~ /^[1-9][0-9]*$/ { print NR": "$0; bad=1 } END { exit bad }' \
    "$WORK/baseline.tsv" > "$WORK/malformed"; then
  echo "::error file=$BASELINE_REL::malformed baseline rows (want path<TAB>SCcode<TAB>positive count):"
  cat "$WORK/malformed"
  exit 1
fi
if [ -n "$(cut -f1,2 "$WORK/baseline.tsv" | uniq -d)" ]; then
  echo "::error file=$BASELINE_REL::duplicate path/code rows: $(cut -f1,2 "$WORK/baseline.tsv" | uniq -d | tr '\n' ' ')"
  exit 1
fi

# join on "path<TAB>code": prints key, baseline count, current count (0 = absent)
compare() {
  awk -F'\t' -v OFS='\t' '
    FILENAME == ARGV[1] { b[$1 FS $2] = $3; next }
    { c[$1 FS $2] = $3 }
    END {
      for (k in b) print k, b[k], (k in c ? c[k] : 0)
      for (k in c) if (!(k in b)) print k, 0, c[k]
    }' "$1" "$2" | LC_ALL=C sort
}

write_baseline() {
  {
    echo "# ShellCheck baseline — shrink-only (issue #2809). Format: path<TAB>SCcode<TAB>count."
    echo "# Generated by: bash .github/scripts/shellcheck-lint.sh --update. Never add rows by hand;"
    echo "# fix the code instead (CONTRIBUTING.md \"Shellcheck baseline\")."
    cat "$1"
  } > "$BASELINE"
}

# --- update mode -------------------------------------------------------------
if [ "$MODE" = update ]; then
  if [ ! -f "$BASELINE" ]; then
    write_baseline "$WORK/current.tsv"
    echo "Seeded $BASELINE_REL: $(sum_counts "$WORK/current.tsv") finding(s) in $(wc -l < "$WORK/current.tsv" | tr -d ' ') row(s)."
    exit 0
  fi
  compare "$WORK/baseline.tsv" "$WORK/current.tsv" > "$WORK/cmp.tsv"
  awk -F'\t' -v OFS='\t' '{ n = ($4 < $3 ? $4 : $3); if (n > 0) print $1, $2, n }' "$WORK/cmp.tsv" > "$WORK/shrunk.tsv"
  write_baseline "$WORK/shrunk.tsv"
  echo "Baseline: $(sum_counts "$WORK/baseline.tsv") -> $(sum_counts "$WORK/shrunk.tsv") finding(s)."
  if awk -F'\t' '$4 > $3 { found = 1 } END { exit !found }' "$WORK/cmp.tsv"; then
    echo "::error::--update never adds findings. New findings remain; fix them (run without --update to list them)."
    exit 1
  fi
  exit 0
fi

# --- check mode ----------------------------------------------------------------
errors=0
compare "$WORK/baseline.tsv" "$WORK/current.tsv" > "$WORK/cmp.tsv"

while IFS=$'\t' read -r path code base cur; do
  if [ "$cur" -gt "$base" ]; then
    errors=$((errors + 1))
    echo "::error file=$path::$code: $cur finding(s), baseline allows $base. New shellcheck findings must be fixed, not baselined."
    num="${code#SC}"
    jq -r --arg f "$path" --argjson c "$num" \
      '.[] | select(.file == $f and .code == $c) | "::error file=\(.file),line=\(.line),col=\(.column)::SC\(.code) (\(.level)): \(.message)"' \
      "$WORK/comments.json"
  elif [ "$cur" -lt "$base" ]; then
    errors=$((errors + 1))
    echo "::error file=$BASELINE_REL::stale row $path $code: baseline $base, now $cur. Shrink it: bash .github/scripts/shellcheck-lint.sh --update"
  fi
done < "$WORK/cmp.tsv"

# Growth check against the base branch's copy of the baseline.
BASE_STATE=""
if [ -n "${SHELLCHECK_LINT_BASE_FILE:-}" ]; then
  if [ "$SHELLCHECK_LINT_BASE_FILE" = none ]; then
    BASE_STATE=absent
  else
    strip_comments "$SHELLCHECK_LINT_BASE_FILE" | LC_ALL=C sort > "$WORK/base.tsv"
    BASE_STATE=present
  fi
elif [ -n "${GITHUB_BASE_REF:-}" ]; then
  if ! git fetch --quiet --no-tags --depth=1 origin "$GITHUB_BASE_REF" 2> "$WORK/fetch.err"; then
    cat "$WORK/fetch.err"
    echo "::error::cannot fetch base branch $GITHUB_BASE_REF to check that the baseline did not grow"
    exit 1
  fi
  if git cat-file -e "FETCH_HEAD:$BASELINE_REL" 2>/dev/null; then
    git show "FETCH_HEAD:$BASELINE_REL" > "$WORK/base.raw"
    strip_comments "$WORK/base.raw" | LC_ALL=C sort > "$WORK/base.tsv"
    BASE_STATE=present
  else
    BASE_STATE=absent
  fi
elif git rev-parse --verify --quiet origin/main >/dev/null; then
  if git cat-file -e "origin/main:$BASELINE_REL" 2>/dev/null; then
    git show "origin/main:$BASELINE_REL" > "$WORK/base.raw"
    strip_comments "$WORK/base.raw" | LC_ALL=C sort > "$WORK/base.tsv"
    BASE_STATE=present
  else
    BASE_STATE=absent
  fi
else
  BASE_STATE=unknown
fi

BASE_TOTAL=""
case "$BASE_STATE" in
  present)
    BASE_TOTAL=$(sum_counts "$WORK/base.tsv")
    while IFS=$'\t' read -r path code was now; do
      if [ "$now" -gt "$was" ]; then
        errors=$((errors + 1))
        echo "::error file=$BASELINE_REL::baseline grew: $path $code was $was on the base branch, now $now. The baseline only shrinks."
      fi
    done < <(compare "$WORK/base.tsv" "$WORK/baseline.tsv")
    ;;
  absent) echo "::notice::base branch has no $BASELINE_REL yet; growth check skipped (bootstrap)." ;;
  unknown) echo "::notice::no base branch to compare against (no GITHUB_BASE_REF, no origin/main); growth check skipped." ;;
esac

TOTAL=$(sum_counts "$WORK/baseline.tsv")
ROWS=$(wc -l < "$WORK/baseline.tsv" | tr -d ' ')
ELAPSED=$(( $(date +%s) - START_TS ))
if [ -n "$BASE_TOTAL" ]; then
  DELTA=$(( TOTAL - BASE_TOTAL ))
  SIZE_LINE="Shellcheck baseline: $TOTAL finding(s) in $ROWS row(s) (base: $BASE_TOTAL, change: $DELTA)."
else
  SIZE_LINE="Shellcheck baseline: $TOTAL finding(s) in $ROWS row(s)."
fi
echo "$SIZE_LINE"
echo "Scanned $NFILES file(s) with shellcheck $SHELLCHECK_VERSION (all severities) in ${ELAPSED}s."
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  printf '%s\n\n' "$SIZE_LINE" >> "$GITHUB_STEP_SUMMARY" 2>/dev/null || true
fi

if [ "$errors" -gt 0 ]; then
  echo "FAIL: shellcheck-lint: $errors error(s) found"
  exit 1
fi
echo "PASS: shellcheck-lint"
