#!/usr/bin/env bash
#
# _common.sh -- shared helpers for the PE-Chip doc generators (tools/ci/*).
#
# Sourced, never executed directly. Provides: repo-root detection, a python3
# that has z3 (if any), and the probe/status/headline trio used by the
# evidence + dashboard generators to run an artifact live and summarise it.
#
# Design rules (same as tools/dashboard/gen_dashboard.sh):
#   * NO `set -e` -- one failing artifact must never abort a generator.
#   * bash 3.2 portable (macOS default): no associative arrays, no `mapfile`.
#   * HONESTY: a missing/erroring artifact is reported "n/a", never invented;
#     every row reports only what its named command actually produced.
#     Measured vs estimate is labelled at the call site. See docs/STANDARD.md.

# Repo root = two levels up from tools/ci/.
ci_root() {
  cd "$(dirname "${BASH_SOURCE[0]:-$0}")/../.." && pwd
}

# A python3 that can `import z3` (the local-flow venv python usually cannot);
# falls back to plain python3 (proofs then honestly show n/a).
find_z3_python() {
  local cand
  for cand in python3 /usr/bin/python3 python; do
    if command -v "$cand" >/dev/null 2>&1 && "$cand" -c "import z3" >/dev/null 2>&1; then
      echo "$cand"; return 0
    fi
  done
  echo python3
}

# status_of <rc> <logfile> -> PASS | FAIL | n/a
status_of() {
  local rc="$1" f="$2"
  if [ "$rc" -eq 0 ]; then
    echo "PASS"
  elif grep -qiE "command not found|no such file|don't know how to build|no rule to make|no module named|not found in|Error: Program|is not installed" "$f" 2>/dev/null; then
    echo "n/a"
  else
    echo "FAIL"
  fi
}

# headline <logfile> <grep-ere> -> one trimmed summary line (<=140 chars)
headline() {
  local f="$1" pat="$2" line=""
  [ -f "$f" ] || { echo "(no output)"; return; }
  [ -n "$pat" ] && line="$(grep -iE "$pat" "$f" 2>/dev/null | head -1)"
  [ -z "$line" ] && line="$(grep -v '^[[:space:]]*$' "$f" 2>/dev/null | tail -1)"
  line="$(printf '%s' "$line" | sed -e 's/^[[:space:]]*//' -e 's/|/\//g')"
  [ "${#line}" -gt 140 ] && line="${line:0:137}..."
  printf '%s' "$line"
}

# probe <workdir> <id> <command> <headline-pat> -> sets ST and HEAD globals.
probe() {
  local wd="$1" id="$2" cmd="$3" pat="$4"
  local f="$wd/$id.log"
  ( eval "$cmd" ) >"$f" 2>&1
  local rc=$?
  ST="$(status_of "$rc" "$f")"
  HEAD="$(headline "$f" "$pat")"
}
