#!/usr/bin/env bash
# =============================================================================
# stress_overnight.sh -- hard overnight stress of the SHIFT-REGISTER + PRECOMPUTED-DUE
# architecture. Hammers the new queue and the whole model/RTL agreement across many random
# seeds, far beyond the committed per-commit counts, and loudly flags ANY mismatch.
#
#   nohup bash tools/stress_overnight.sh &   (or run via the harness in background)
#
# Each ROUND (new seed) runs:
#   1. PIFO differential (generated src/pifo.v == independent reference), 1,000,000 ops
#   2. Whole-chip fuzz (real Hardcaml sequencer == emulator), 100,000 random programs
#   3. every ~5 rounds: certifier soundness over 5,000,000 programs + 200 on real gates
#   4. every ~10 rounds: full `dune runtest` (41 protocols + all model agreements)
# Exit/stop is by the caller; it logs a running PASS/FAIL tally and prints "STRESS FAIL"
# with the seed on any failure so a regression is impossible to miss.
# =============================================================================
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"; cd "$ROOT" || exit 1
export PATH="$ROOT/_opam/bin:/opt/homebrew/bin:$PATH"
eval "$(opam env 2>/dev/null || true)"
IV=$(command -v iverilog); VVP=$(command -v vvp)

LOG="$ROOT/tools/stress_overnight.results.log"
: > "$LOG"
say(){ echo "[$(date +%H:%M:%S)] $*" | tee -a "$LOG"; }

PASS=0; FAIL=0
fail(){ FAIL=$((FAIL+1)); say "STRESS FAIL (seed=$1): $2"; }
okk(){  PASS=$((PASS+1)); }

say "=== overnight stress START (shift-register + precomputed-due) ==="

# compile the differential once
"$IV" -g2012 -o /tmp/stress_pd.vvp formal/pifo_diff_tb.v src/pifo.v 2>/tmp/stress_pd.log \
  || { say "FATAL: differential failed to compile"; cat /tmp/stress_pd.log; exit 1; }

round=0
while true; do
  round=$((round+1))
  seed=$(( (round * 7919 + 101) % 2000000000 ))

  # 1) PIFO differential, 1M ops at this seed
  if "$VVP" /tmp/stress_pd.vvp +SEED=$seed +ITERS=1000000 2>&1 | grep -q "PIFO-DIFF PASS"; then
    okk
  else
    fail "$seed" "PIFO differential (1M ops)"
  fi

  # 2) whole-chip fuzz: real sequencer == emulator, 100k random programs
  if dune exec ./test/fuzz/fuzz_test.exe -- "$seed" 100000 >/tmp/stress_fuzz.log 2>&1 \
     && grep -q "mismatches=0" /tmp/stress_fuzz.log; then okk
  else fail "$seed" "fuzz 100k (see /tmp/stress_fuzz.log)"; fi

  # 3) certsound every 5 rounds: 5M programs + 200 on real gates
  if [ $((round % 5)) -eq 0 ]; then
    if dune exec ./test/certsound/certsound_test.exe -- "$seed" 5000000 200 >/tmp/stress_cert.log 2>&1 \
       && grep -qiE "E9 met|sound" /tmp/stress_cert.log; then okk; else fail "$seed" "certsound 5M"; fi
  fi

  # 4) full protocol suite every 10 rounds
  if [ $((round % 10)) -eq 0 ]; then
    if dune runtest >/tmp/stress_dune.log 2>&1; then okk; else fail "$seed" "dune runtest (41 protocols)"; fi
  fi

  say "round $round done (seed=$seed) -- cumulative PASS=$PASS FAIL=$FAIL"
done
