#!/usr/bin/env bash
# run_cov.sh -- E17 RTL coverage (line + toggle) via Verilator --coverage --binary.
#
# Reproduces the whole flow from the repo root:
#   source local-flow/env.sh        # puts verilator 5.044 (nix) on PATH
#   bash test/rtlcov/run_cov.sh
#
# Builds the generated RTL (src/*.v) + the coverage testbench with coverage
# instrumentation, runs it, and annotates + summarises the result. Verilator
# emits many WIDTH/UNUSED lint warnings on Yosys-generated netlists; we build
# with -Wno-fatal -Wno-lint so a lint warning never aborts the coverage build.
# We deliberately do NOT `set -e` around the verilator/sim steps for the same
# reason -- a non-zero lint exit must not kill the run.
set -uo pipefail

# --- locate repo root (dir containing src/pe_soc.v), independent of CWD ---
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
COV="$ROOT/test/rtlcov"
cd "$ROOT"

if ! command -v verilator >/dev/null 2>&1; then
  echo "ERROR: verilator not on PATH -- run 'source local-flow/env.sh' first." >&2
  exit 1
fi
echo "verilator: $(verilator --version | head -1)"

SRC="src/sequencer.v src/pifo.v src/pe_soc.v src/prog_mem_flop.v"
WORK="$COV/work"
rm -rf "$WORK"; mkdir -p "$WORK"

# ---- single run: self-contained cov_tb exercises the full opcode mix ----
# --coverage         = line + toggle (+ user) coverage
# --binary --timing  = compile the pure-Verilog TB with # delays, no C++ main
# +define+SIM        = zero prog_mem at t=0 (defined-only inputs)
echo "=== verilating + building (coverage) ==="
verilator --binary --timing --coverage \
  -Wno-fatal -Wno-lint \
  +define+SIM \
  --top-module cov_tb \
  --Mdir "$WORK/obj" -o cov_sim \
  $SRC "$COV/cov_tb.v" 2>&1 | tail -20

if [ ! -x "$WORK/obj/cov_sim" ]; then
  echo "ERROR: build failed -- no simulator produced." >&2
  exit 1
fi

echo "=== running simulation ==="
( cd "$WORK" && ./obj/cov_sim )   # writes $WORK/coverage.dat

if [ ! -f "$WORK/coverage.dat" ]; then
  echo "ERROR: no coverage.dat produced." >&2
  exit 1
fi

# ---- merge (single file here, but keep the merge step for extensibility) ----
echo "=== merging coverage ==="
verilator_coverage --write "$COV/merged.dat" "$WORK/coverage.dat" >/dev/null 2>&1
verilator_coverage --write-info "$COV/coverage.info" "$WORK/coverage.dat" >/dev/null 2>&1 || true

# ---- annotate: per-file, per-line/point hit counts under annotated/ ----
echo "=== annotating ==="
rm -rf "$COV/annotated"; mkdir -p "$COV/annotated"
verilator_coverage --annotate "$COV/annotated" --annotate-min 1 "$WORK/coverage.dat" \
  > "$COV/annotate.log" 2>&1 || true

# ---- per-module line% / toggle% summary (parsed from coverage.dat) ----
# -I: isolated mode, so a planted module on the path cannot be imported.
echo "=== summary ==="
python3 -I "$COV/summarize.py" "$WORK/coverage.dat"
python3 -I "$COV/summarize.py" "$WORK/coverage.dat" --list > "$COV/uncovered.txt"

echo
echo "Done. Artifacts:"
echo "  $WORK/coverage.dat         raw coverage"
echo "  $COV/annotated/            per-file annotated source (uncovered points flagged)"
echo "  $COV/coverage.info         lcov-format info"
echo "  $COV/uncovered.txt         full per-point summary + uncovered line/toggle list"
echo "  $COV/README.md             line%/toggle% per module + written waivers"
