#!/usr/bin/env bash
#
# gen_dashboard.sh -- checklist I3: the PE-Chip verification dashboard.
#
# ONE reproducible page aggregating verification status: formal proofs,
# differential/fuzz, coverage, mutation, protocol oracles and silicon/GDS.
# It is GENERATED, not hand-maintained, so every number traces to the command
# that produced it.
#
# Usage (from the repo root):
#     export PATH=_opam/bin:$PATH
#     source local-flow/env.sh        # only needed for the yosys/iverilog row
#     bash tools/dashboard/gen_dashboard.sh
#
# What it runs here (fast): the OCaml tests via `dune exec`, the z3 proofs via
# python3, and the RTL-mutation shell proof if yosys+iverilog are on PATH.
# What it does NOT run (slow EDA / CI): the full GDS harden, SDF gate-level sim
# and the symbolic reset proof -- those rows are reported "last known / CI" from
# docs/evidence.md, ROADMAP.md and docs/metrics.md, and labelled as such.
#
# HONESTY: a missing/erroring artifact is reported "n/a", never invented; a row
# never claims more than the command it names actually printed. See STANDARD.md §6.
#
# NOTE: deliberately no `set -e` -- one failing artifact must not abort the run.
# Portable to bash 3.2 (macOS default): no associative arrays.

# ----------------------------------------------------------------------------
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/../.." && pwd)"
cd "$ROOT" || { echo "cannot cd to repo root $ROOT" >&2; exit 1; }

OUT="docs/verification_dashboard.md"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PROOFS="$TMP/proofs.md"
DIFF="$TMP/diff.md"
COVMUT="$TMP/covmut.md"
ORACLE="$TMP/oracle.md"
: >"$PROOFS"; : >"$DIFF"; : >"$COVMUT"; : >"$ORACLE"

N_PROOF_PASS=0 ; N_PROOF_TOT=0
N_TEST_PASS=0  ; N_TEST_TOT=0

# pick a python3 that actually has z3 (the local-flow venv python usually does NOT)
PY=""
for cand in python3 /usr/bin/python3 python; do
  if command -v "$cand" >/dev/null 2>&1 && "$cand" -c "import z3" >/dev/null 2>&1; then
    PY="$cand"; break
  fi
done
[ -z "$PY" ] && PY="python3"   # fall back; proofs then show n/a honestly

# ----------------------------------------------------------------------------
# status_of <rc> <logfile> -> PASS | FAIL | n/a
status_of() {
  local rc="$1" f="$2"
  if [ "$rc" -eq 0 ]; then
    echo "PASS"
  elif grep -qiE "command not found|no such file|don't know how to build|no rule to make|no module named|not found in|Error: Program" "$f" 2>/dev/null; then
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

# probe <id> <command> <headline-pat> -> sets ST and HEAD globals
probe() {
  local id="$1" cmd="$2" pat="$3"
  local f="$TMP/$id.log"
  ( eval "$cmd" ) >"$f" 2>&1
  local rc=$?
  ST="$(status_of "$rc" "$f")"
  HEAD="$(headline "$f" "$pat")"
}

# ----------------------------------------------------------------------------
echo "gen_dashboard: running verification artifacts (this takes a few minutes)..." >&2

# ===== z3 formal proofs =====================================================
# fields: id | script | property | headline-pat
Z3="atomic_multipin_z3|atomic_multipin_z3.py|atomic masked multi-pin write: order-independent compose, later-wins, oe/HiZ|ALL PROPERTIES PROVEN
wrap_safe_time_z3|wrap_safe_time_z3.py|wrap-safe serial-number fire rule loses no deadline across wrap|ALL PROPERTIES PROVEN
backpressure_z3|backpressure_z3.py|no loss/dup/reorder, occ in [0,N], refusal exactly at full (unbounded)|ALL A5 BACKPRESSURE
timely_z3|timely_z3.py|timely delivery under A1 (incr fire-times) + A2 (e<=f), model level|timely-delivery.*PROVEN
progress_z3|progress_z3.py|progress / no-deadlock: stalls justified, WAITPIN release, no livelock|No deadlock|PROVEN
inverse_symbolic|inverse_symbolic.py|decode(emit x)=x + injective, payload SYMBOLIC (UART+SPI families)|symbolic proofs PASSED
minsel_z3|minsel_z3.py|PIFO min-select returns the min valid key (N=16, W=16)|min-select is CORRECT
pifo_z3|pifo_z3.py|full PIFO one-cycle transition correct (head/pop/insert/occupancy)|transition.*CORRECT"

while IFS='|' read -r id script prop pat; do
  [ -z "$id" ] && continue
  cmd="$PY formal/$script"
  probe "$id" "$cmd" "$pat"
  printf '| `%s` | %s | z3 | **%s** | %s | `%s` |\n' \
    "$script" "$prop" "$ST" "$HEAD" "$cmd" >>"$PROOFS"
  N_PROOF_TOT=$((N_PROOF_TOT+1))
  [ "$ST" = "PASS" ] && N_PROOF_PASS=$((N_PROOF_PASS+1))
done <<EOF
$Z3
EOF

# ===== RTL mutation shell proof (needs yosys + iverilog) ====================
if command -v yosys >/dev/null 2>&1 && command -v iverilog >/dev/null 2>&1; then
  probe pifo_mutation "bash formal/pifo_mutation.sh" "mutation score"
  MUT_ST="$ST"; MUT_HEAD="$HEAD"
else
  MUT_ST="n/a"
  MUT_HEAD="yosys/iverilog not on PATH -- source local-flow/env.sh to run (last known: 4/4 killed, evidence.md E16)"
fi

# ===== OCaml tests ==========================================================
# oc <section-file> <id> <exe> <headline-pat> <scope-text>  (generic 5-col row)
oc() {
  local sec="$1" id="$2" exe="$3" pat="$4" scope="$5"
  local cmd="dune exec ./$exe"
  probe "$id" "$cmd" "$pat"
  printf '| `%s` | %s | **%s** | %s | `%s` |\n' \
    "$(basename "$exe")" "$scope" "$ST" "$HEAD" "$cmd" >>"$sec"
  N_TEST_TOT=$((N_TEST_TOT+1))
  [ "$ST" = "PASS" ] && N_TEST_PASS=$((N_TEST_PASS+1))
}

# -- differential / fuzz --
oc "$DIFF" fuzz test/fuzz/fuzz_test.exe "programs=[0-9].*mismatches=[0-9]" \
  "random well-formed programs: real Hardcaml sequencer (Cyclesim) == emulator appointment stream"
oc "$DIFF" execsim test/execsim/execsim.exe "sequencer executes the ISA identically" \
  "real sequencer == emulator: UART / SPI-MSB / mixed / reactive (across WAITPIN) / recognizer"
# the 20k-op PIFO differential is run as the mutation baseline:
printf '| `%s` | generated `src/pifo.v` vs independent spec-first reference, 20k random insert/pop ops | **%s** | %s (differential run as mutation baseline) | `%s` |\n' \
  "pifo_diff_tb.v" "$MUT_ST" "$MUT_HEAD" "bash formal/pifo_mutation.sh" >>"$DIFF"

# -- coverage & mutation --
oc "$COVMUT" coverage test/coverage/coverage_test.exe "bins: .*COVERED" \
  "functional coverage closure (E17)"
printf '| `%s` | RTL mutation score (E16): faults in the PIFO design caught by the 20k-op differential | **%s** | %s | `%s` |\n' \
  "pifo_mutation.sh" "$MUT_ST" "$MUT_HEAD" "bash formal/pifo_mutation.sh" >>"$COVMUT"
oc "$COVMUT" mutation test/mutation/mutation_test.exe "faults killed:|payload-corrupting" \
  "waveform/oracle mutation: payload-corrupting faults killed, equivalents survive"

# -- protocol oracles --
oc "$ORACLE" breadth  test/breadth/breadth_test.exe   "^breadth:"  "16 protocols (SWD, 9b-UART, Servo, IR-NEC, DShot, CAN, Stepper, WS2811, SENT, BMC/SPDIF, Gray-bus, Triac, PWM, APA102, RC5, DMX512)"
oc "$ORACLE" breadth2 test/breadth2/breadth2_test.exe "^breadth2:" "9 protocols (LIN, MIDI, SDI-12, I2S, PS/2, CAN+stuffing, Wiegand, DMX512, DCC)"
oc "$ORACLE" breadth3 test/breadth3/breadth3_test.exe "^breadth3:" "5 hostile protocols (DHT22, N64/GC joybus, Sony SIRC, HX711, TM1637)"
oc "$ORACLE" breadth4 test/breadth4/breadth4_test.exe "^breadth4:" "3 hostile protocols (3-wire shared-data SPI, 1-Wire overdrive, HDQ)"
oc "$ORACLE" uart_stress test/uart_stress/uart_stress_test.exe "total frames exercised" "UART complete (C1): 50 (width x parity x stop) combos; framing/parity errors flagged"
oc "$ORACLE" spi_stress  test/spi_stress/spi_stress_test.exe   "total transfers exercised" "SPI complete (C2): 32 (mode x order x width) combos + >queue-depth transfers"
oc "$ORACLE" i2c_stress  test/i2c_stress/i2c_stress_test.exe   "scenarios: [0-9]" "I2C: 7/10-bit, ACK/NACK, repeated-START, clock-stretch on open-drain lines"
oc "$ORACLE" cert_examples test/cert_examples/cert_examples_test.exe "examples are BOTH certified" "certified example library (D5): 8 classes, each certifier-clean + oracle round-trip"
oc "$ORACLE" robustness  test/robustness/robustness_test.exe   "robustness checks run" "receiver robustness (E18): malformed input flagged, decoders never wedge"
oc "$ORACLE" latency     test/latency/latency_test.exe         "reaction latency =" "reaction latency on the real sequencer (G5)"
oc "$ORACLE" isaref      test/isaref/isaref_test.exe           "matches the Isa definition" "generated ISA manual == single ISA definition (D2)"

# ----------------------------------------------------------------------------
STAMP="$(date '+%Y-%m-%d %H:%M:%S %Z')"
COMMIT="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
BRANCH="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown)"

{
cat <<EOF
# PE-Chip verification dashboard (checklist I3)

_Generated by \`tools/dashboard/gen_dashboard.sh\` -- do not edit by hand._

- Generated: **$STAMP**
- Commit: \`$COMMIT\` on \`$BRANCH\`
- Regenerate: \`export PATH=_opam/bin:\$PATH; source local-flow/env.sh; bash tools/dashboard/gen_dashboard.sh\`

**Summary (this run): $N_PROOF_PASS/$N_PROOF_TOT z3 proofs PROVEN, $N_TEST_PASS/$N_TEST_TOT fast tests PASS, PIFO RTL mutation $MUT_ST, ~41 protocols oracle-checked.**

Fast artifacts (OCaml tests, z3 proofs, RTL mutation) are **run live** by this script.
Slow EDA artifacts (full GDS harden, SDF gate-level sim, the symbolic \`reset_proof.sh\`)
are **not run here**; their rows are marked _last known / CI_ and sourced from
\`docs/evidence.md\`, \`ROADMAP.md\` and \`docs/metrics.md\`. Status key: PASS = exit 0 this
run · FAIL = ran, assertion failed · n/a = could not run here.

## Formal proofs (run live)

| artifact | property | tool | status | headline | command |
|---|---|---|---|---|---|
EOF
cat "$PROOFS"

cat <<'EOF'

## Formal proofs (slow EDA -- last known / CI, not run here)

| artifact | property | tool | status | command |
|---|---|---|---|---|
| `reset_proof.sh` | reset from ANY initial flop state: sequencer pc/now=0, PIFO empty, occ=0 | yosys SAT (2-frame, symbolic start) | last known **5 PROVEN** (evidence.md A7/E3) | `source local-flow/env.sh; bash formal/reset_proof.sh` |
| `queue_inv` miter | RTL == post-synth gate netlist (synthesis correctness) | yosys miter + sat -tempinduct | last known **induction SUCCESS** (evidence.md) | yosys (see evidence.md) |
| `pifo.v` SAT | PIFO min-select non-empty flag correct, all states | yosys sat -prove (minisat) | last known **SAT SUCCESS** (evidence.md); z3 `minsel_z3` agrees above | yosys (see evidence.md) |

## Differential / fuzz (run live)

| artifact | scope | status | result | command |
|---|---|---|---|---|
EOF
cat "$DIFF"

cat <<'EOF'

_Note: default `fuzz_test.exe` run shown above is one seed; evidence.md records 16,000 programs across three seeds (with `SET_CFG`), 0 mismatches._

## Coverage & mutation (run live)

| artifact | scope | status | result | command |
|---|---|---|---|---|
EOF
cat "$COVMUT"

cat <<'EOF'

## Protocol oracles (run live)

Every protocol is generated from the **one** frozen ISA and checked by an
**independent oracle** (a decoder written from the spec, not shared with the generator).

| artifact | scope | status | result | command |
|---|---|---|---|---|
EOF
cat "$ORACLE"

cat <<'EOF'

**Protocol count:** `docs/metrics.md` (G1) records **~41** protocols across 6+ signalling
families -- core 8 + breadth 16 + breadth2 9 + breadth3 5 + breadth4 3 -- each from the one
ISA and each checked by an independent oracle. Counts above are what each test printed this run.

## Silicon / GDS (last known / CI -- not run here)

Slow EDA flow; these are **read** from `docs/evidence.md`, `docs/metrics.md` and `ROADMAP.md`
(checklist F1), not run by this script.

| item | last status | source |
|---|---|---|
| TT `gds` job | **SUCCESS** (commit d0afd83) | ROADMAP F1 (CI: `tt-gds-action`) |
| TT `precheck` job | **SUCCESS** | ROADMAP F1 (CI) |
| TT `gl_test` job | **SUCCESS** | ROADMAP F1 (CI) |
| Routing / DRC / LVS | **0 routing violations, LVS clean, KLayout+Magic DRC clean** | metrics.md; LibreLane / IHP CMOS5L |
| Setup / hold timing | meets 50 MHz; GDS STA clean (3 PVT corners); submission run +11.57 ns setup / +0.13 ns hold | metrics.md; evidence.md (TT submission) |
| Clock frequency | **50 MHz** (20 ns) submission; sequencer ~96 MHz standalone | metrics.md (LibreLane STA; yosys+OpenSTA) |
| Area -- submission SoC (flop memory) | **~290,000 um2** est. (4x4 tiles, ~48% density) after A2 widened the queue | metrics.md (yosys synth + GDS run) |
| Area -- PIFO (16 entries) | **106,397 um2** (A2: payload 6->34 bits) | metrics.md (yosys synth on `src/pifo.v`) |
| Area -- sequencer | **~13,500 um2** | metrics.md (yosys synth on `src/sequencer.v`) |
| Program SRAM (512x32, Track 2) | 79,720 um2 (~14.5% of 6x4) | metrics.md (prior IHP SRAM harden) |

_Honest note: these GDS/area figures span slightly different tile configs across docs as the
design grew (A1 32-bit time, A2 multi-pin). metrics.md (G1) is the current headline source; the
evidence.md TT-submission GDS was built on pre-fix RTL and is flagged there for re-harden._

---

_Honesty: every row reports only what its named command actually produced; artifacts not run
here are labelled "last known / CI"; nothing is invented. Claim-language and evidence-level
discipline per `docs/STANDARD.md` §6 (and §0 evidence levels)._
EOF
} > "$OUT"

echo "gen_dashboard: wrote $OUT" >&2
echo "gen_dashboard: $N_PROOF_PASS/$N_PROOF_TOT z3 proofs PROVEN, $N_TEST_PASS/$N_TEST_TOT fast tests PASS, mutation $MUT_ST (python: $PY)" >&2
