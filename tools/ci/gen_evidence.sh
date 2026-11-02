#!/usr/bin/env bash
#
# gen_evidence.sh -- checklist I1: the evidence ledger, GENERATED + GATED.
#
# SOURCE OF TRUTH: tools/ci/evidence.tsv  (claim-id, claim, command, pat, section).
# That file -- not this script, and not the prose in docs/evidence.md -- is the
# canonical list of claims. Each row maps:  claim -> the command that proves it
# -> (at render time) the latest live result -> commit -> date.
#
# This script does two jobs:
#
#  1. GATE  (`--check`): deterministic, environment-independent. This is the I1
#     "a claim with no ledger entry fails the docs build" check. It fails
#     (exit 2) if EITHER:
#        (a) a row in evidence.tsv has an EMPTY command         -- a claim with
#            no proving command is not a ledger entry; or
#        (b) a `claim:<id>` anchor in docs/evidence.md has NO row in
#            evidence.tsv -- a doc claim with no ledger entry.
#     It also WARNS (non-fatal) if a non-ledger-only row is not anchored in the
#     doc, so new ledger entries get narrated.
#     HONEST LIMIT: the doc side only checks claims explicitly TAGGED with a
#     `claim:<id>` HTML-comment anchor. It does NOT do NLP to discover untagged
#     prose claims -- tagging a claim is the author's deliberate act of putting
#     it under the ledger. The gate guarantees every TAGGED claim resolves to a
#     ledger entry that has a command; it cannot catch a sentence nobody tagged.
#
#  2. RENDER (default, or after the gate when no `--check`): NON-deterministic.
#     Runs each command live and writes docs/evidence_generated.md recording
#     claim / command / live result (PASS/FAIL/n/a + one-line headline) / commit
#     / date. Because it embeds commit+date it is published by CI as an artifact,
#     NOT drift-guarded. The slow EDA/z3 rows show `n/a` unless their tools are on
#     PATH (`source local-flow/env.sh`); n/a is reported, never invented.
#
# SPLIT (honest): the GATE is what the docs build enforces. Live command
# EXECUTION for pass/fail is owned by the real CI test jobs (dune runtest, the
# z3/yosys formal jobs); the render here is a convenience snapshot, best-effort.
#
#   export PATH=_opam/bin:$PATH
#   source local-flow/env.sh                 # only for the yosys/iverilog rows
#   bash tools/ci/gen_evidence.sh            # gate + render
#   bash tools/ci/gen_evidence.sh --check    # gate only (fast; the docs-build gate)
#
# Exit: 0 = gate passed (and, in default mode, render written). 2 = gate failed.
# No `set -e`; bash 3.2 portable (macOS default: no associative arrays).

. "$(dirname "${BASH_SOURCE[0]:-$0}")/_common.sh"
ROOT="$(ci_root)"; cd "$ROOT" || exit 1

TSV="tools/ci/evidence.tsv"
DOC="docs/evidence.md"
OUT="docs/evidence_generated.md"

CHECK_ONLY=0
[ "${1:-}" = "--check" ] && CHECK_ONLY=1

[ -f "$TSV" ] || { echo "gen_evidence: missing source of truth $TSV" >&2; exit 2; }

# --- read evidence.tsv into parallel indexed arrays (bash 3.2, no assoc) ------
# NB: we read the whole line and split with `cut`, NOT `IFS=$'\t' read`: TAB is
# an IFS-whitespace char, so `read` would COLLAPSE consecutive tabs and silently
# swallow an EMPTY field -- exactly the empty-command case the gate must catch.
# `cut -f` keeps empty fields, so an empty command stays empty.
IDS=(); CLAIMS=(); CMDS=(); PATS=(); SECS=()
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in ''|\#*) continue ;; esac   # skip blanks + comments
  id="$(  printf '%s' "$line" | cut -f1)"
  claim="$(printf '%s' "$line" | cut -f2)"
  cmd="$( printf '%s' "$line" | cut -f3)"
  pat="$( printf '%s' "$line" | cut -f4)"
  sec="$( printf '%s' "$line" | cut -f5)"
  [ -n "$id" ] || continue
  IDS+=("$id"); CLAIMS+=("$claim"); CMDS+=("$cmd"); PATS+=("$pat"); SECS+=("$sec")
done < "$TSV"
NROWS=${#IDS[@]}
[ "$NROWS" -gt 0 ] || { echo "gen_evidence: $TSV has no claim rows" >&2; exit 2; }

ID_LIST=" ${IDS[*]} "   # space-padded for word-boundary membership tests

# =====================================================================
# 1. GATE  (deterministic; this is the I1 docs-build check)
# =====================================================================
VIOL=0

# (a) every ledger row must carry a command
i=0
while [ "$i" -lt "$NROWS" ]; do
  c="${CMDS[$i]}"
  # treat an all-whitespace command as empty
  case "$(printf '%s' "$c" | tr -d '[:space:]')" in
    '') echo "gen_evidence: GATE FAIL -- claim '${IDS[$i]}' has NO command in $TSV" >&2
        VIOL=$((VIOL+1)) ;;
  esac
  i=$((i+1))
done

# (b) every claim:<id> anchor in docs/evidence.md must resolve to a ledger row
DOC_IDS=""
if [ -f "$DOC" ]; then
  DOC_IDS="$(grep -oE 'claim:[A-Za-z0-9_.+-]+' "$DOC" 2>/dev/null \
            | sed 's/^claim://' | sort -u)"
fi
for tok in $DOC_IDS; do
  case "$ID_LIST" in
    *" $tok "*) : ;;
    *) echo "gen_evidence: GATE FAIL -- docs/evidence.md tags claim '$tok' but it has NO entry in $TSV" >&2
       VIOL=$((VIOL+1)) ;;
  esac
done

# (warn, non-fatal) non-ledger-only rows that are not anchored in the doc
DOC_LIST=" $(printf '%s ' $DOC_IDS)"
i=0
while [ "$i" -lt "$NROWS" ]; do
  if [ "${SECS[$i]}" != "ledger-only" ]; then
    case "$DOC_LIST" in
      *" ${IDS[$i]} "*) : ;;
      *) echo "gen_evidence: note -- claim '${IDS[$i]}' (section ${SECS[$i]}) has no claim:${IDS[$i]} anchor in $DOC" >&2 ;;
    esac
  fi
  i=$((i+1))
done

if [ "$VIOL" -gt 0 ]; then
  echo "gen_evidence: GATE FAILED with $VIOL violation(s)." >&2
  exit 2
fi
echo "gen_evidence: GATE OK -- $NROWS ledger rows, all with commands; all tagged doc claims resolve." >&2

[ "$CHECK_ONLY" -eq 1 ] && exit 0

# =====================================================================
# 2. RENDER  (non-deterministic; runs each command live)
# =====================================================================
PY="$(find_z3_python)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
ROWS="$TMP/rows"; : >"$ROWS"
N_PASS=0; N_TOT=0

echo "gen_evidence: running $NROWS claims live (a few minutes) ..." >&2
i=0
while [ "$i" -lt "$NROWS" ]; do
  probe "$TMP" "r$i" "${CMDS[$i]}" "${PATS[$i]}"
  printf '| `%s` | %s | `%s` | **%s** | %s |\n' \
    "${IDS[$i]}" "${CLAIMS[$i]}" "${CMDS[$i]}" "$ST" \
    "$(printf '%s' "$HEAD" | sed 's/|/\\|/g')" >>"$ROWS"
  N_TOT=$((N_TOT+1))
  [ "$ST" = "PASS" ] && N_PASS=$((N_PASS+1))
  i=$((i+1))
done

STAMP="$(date '+%Y-%m-%d %H:%M:%S %Z')"
COMMIT="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
BRANCH="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)"

{
cat <<EOF
# PE-Chip — evidence ledger (checklist I1, generated)

_Generated by \`tools/ci/gen_evidence.sh\` from the source of truth
\`tools/ci/evidence.tsv\` — do not edit by hand._
_CI-generated companion to the hand-written \`docs/evidence.md\` (which carries the
fuller narrative + GDS tables, with a \`claim:<id>\` anchor per tracked claim). Every
row here is backed by the command that was RUN and the result it printed this run —
the I1 "no claim without a ledger entry" gate (\`gen_evidence.sh --check\`). A
missing/erroring artifact is reported \`n/a\` (e.g. yosys/iverilog/z3 rows unless the
tools are on PATH), never invented._

- Generated: **$STAMP**
- Commit: \`$COMMIT\` on \`$BRANCH\`
- Source of truth: \`tools/ci/evidence.tsv\` ($NROWS rows) · docs-build gate: \`bash tools/ci/gen_evidence.sh --check\`
- python (z3): \`$PY\`
- Regenerate: \`export PATH=_opam/bin:\$PATH; source local-flow/env.sh; bash tools/ci/gen_evidence.sh\`

**This run: $N_PASS/$N_TOT claims PASS** (n/a = tool not available in this environment).
Status key: PASS = exit 0 this run · FAIL = ran, assertion failed · n/a = could not run here.

| Claim id | Claim | Command (run live) | Result | Headline |
|---|---|---|---|---|
EOF
cat "$ROWS"
cat <<'EOF'

---

_Honesty: every row reports only what its named command actually produced; nothing is
invented. EDA/z3-gated rows show n/a when those tools are not on PATH — run
`export PATH=_opam/bin:$PATH; source local-flow/env.sh` to execute them. The GATE
(`--check`) is the build-blocking part and is deterministic; live pass/fail execution is
owned by the CI test jobs. Claim-language and evidence-level discipline per
`docs/STANDARD.md` §6 (and §0 evidence levels)._
EOF
} > "$OUT"

echo "gen_evidence: wrote $OUT ($N_PASS/$N_TOT PASS, commit $COMMIT, python $PY)" >&2
