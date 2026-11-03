#!/usr/bin/env bash
# =============================================================================
# repro.sh -- checklist I2: the ONE-COMMAND fast reproducible suite.
#
#   bash tools/repro.sh
#
# Runs the fast, EDA-free evidence of PE-Chip in a single command: the OCaml
# model/differential tests, the per-example compile==interp obligation (E10),
# the z3 formal proofs, and (if sigrok-cli is installed) the third-party
# protocol-decoder oracles (E12). It does NOT run the slow LibreLane/yosys/
# OpenSTA GDS flow -- that needs `source local-flow/env.sh` (or the nix flake),
# and is listed at the end as the follow-on command, honestly labelled.
#
# Pinned environment for byte-reproducibility: see `Dockerfile` / `flake.nix`
# in the repo root (tool versions documented there and in `docs/ai_use.md`).
#
# Exit code: 0 iff every REQUIRED fast artifact passed. sigrok rows are
# best-effort (skipped-not-failed when sigrok-cli is absent), mirroring CI.
# No `set -e`: one failing artifact must not abort the run. bash 3.2 portable.
# =============================================================================
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." && pwd)"
cd "$ROOT" || exit 1

# dune on PATH (project-local opam switch), plus homebrew for sigrok-cli.
export PATH="$ROOT/_opam/bin:/opt/homebrew/bin:$PATH"
[ -n "${OPAMROOT:-}" ] || export OPAMROOT="$HOME/.opam"
eval "$(opam env 2>/dev/null || true)"

# a python3 that can import z3 (proofs show n/a honestly otherwise)
PY=""
for cand in python3 /usr/bin/python3 python; do
  if command -v "$cand" >/dev/null 2>&1 && "$cand" -c "import z3" >/dev/null 2>&1; then PY="$cand"; break; fi
done
[ -z "$PY" ] && PY="python3"

PASS=0; FAIL=0; SKIP=0
run() {   # run <label> <required:0|1> <command...>
  local label="$1" req="$2"; shift 2
  printf '\n\033[1m== %s ==\033[0m\n' "$label"
  if "$@"; then
    printf '\033[32m  PASS: %s\033[0m\n' "$label"; PASS=$((PASS+1))
  else
    local rc=$?
    if [ "$rc" -eq 2 ]; then
      printf '\033[33m  SKIP: %s (tool not installed)\033[0m\n' "$label"; SKIP=$((SKIP+1))
    else
      printf '\033[31m  FAIL: %s (rc=%d)\033[0m\n' "$label" "$rc"; FAIL=$((FAIL+1))
    fi
  fi
}

echo "repro: fast suite starting (python-z3: $PY)"

# --- OCaml model / differential / single-source-ISA tests --------------------
run "E10 compile==interp proof obligation (exhaustive over payloads)" 1 \
  dune exec ./test/compile_smt/compile_smt.exe
run "DSL compile==interp across protocol classes"                     1 \
  dune exec ./test/dsl/dsl_test.exe
run "Real Hardcaml sequencer == emulator (execsim)"                   1 \
  dune exec ./test/execsim/execsim.exe
run "Differential fuzz: random programs, RTL == emulator (E15)"       1 \
  dune exec ./test/fuzz/fuzz_test.exe
run "Generated ISA manual == single ISA definition (D2)"              1 \
  dune exec ./test/isaref/isaref_test.exe

# --- z3 formal proofs (fast) -------------------------------------------------
run "z3: atomic masked multi-pin write algebra (A2)"                  1 "$PY" formal/atomic_multipin_z3.py
run "z3: wrap-safe serial-number fire rule (A1)"                      1 "$PY" formal/wrap_safe_time_z3.py
run "z3: backpressure no-loss/dup/reorder (A5)"                       1 "$PY" formal/backpressure_z3.py
run "z3: sorted shift-register PIFO correct (head=min, inductive) (E2)" 1 "$PY" formal/pifo_sorted_z3.py

# --- third-party sigrok oracles (best-effort: SKIP if sigrok-cli absent) -----
run "E12: sigrok UART + SPI oracle"                                   0 bash test/sigrok/run_sigrok.sh
run "E12: sigrok I2C oracle (SDA/SCL capture + i2c decoder)"          0 bash test/sigrok/run_sigrok_i2c.sh

# --- summary -----------------------------------------------------------------
printf '\n============================================================\n'
printf 'repro: %d PASS, %d FAIL, %d SKIP\n' "$PASS" "$FAIL" "$SKIP"
printf 'Slow EDA (not run here): source local-flow/env.sh (or `nix develop`), then:\n'
printf '  bash tools/dashboard/gen_dashboard.sh   # full verification dashboard\n'
printf '  bash formal/reset_proof.sh              # yosys symbolic reset proof\n'
printf '  python tt/tt_tool.py --harden --ihp --no-docker   # RTL -> GDS\n'
printf '============================================================\n'
[ "$FAIL" -eq 0 ]
