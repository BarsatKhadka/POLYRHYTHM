#!/usr/bin/env bash
# =============================================================================
# cdc_lint.sh  --  PE-Chip clause A6 + F4
#
#   A6/F4 = clock-domain-crossing + lint: show the generated RTL is clean
#           single-clock logic with a disciplined input synchronizer and
#           ZERO real lint violations.
#
# Two independent engines are run and both must pass:
#
#   (1) Verilator --lint-only -Wall over the whole chip. The generated RTL
#       (sequencer.v / pifo.v are Yosys-emitted) trips four *benign* warning
#       classes; each is -Wno-'d WITH A DOCUMENTED REASON below. Any OTHER
#       warning -- a real one (UNOPTFLAT comb-loop, LATCH, MULTIDRIVEN,
#       BLKSEQ, IMPLICIT, PINMISSING, SELRANGE, ...) -- is NOT waived and
#       fails the script.
#
#   (2) Yosys single-clock check: read_verilog; hierarchy; proc; (flatten);
#       check -assert, then assert that EXACTLY ONE clock net (clk) drives
#       every flop/memory and there is no negedge / gated / generated clock.
#
# Usage:   source ../../local-flow/env.sh   # once, for verilator+yosys
#          ./cdc_lint.sh
# Exit 0 = both engines clean.
# =============================================================================
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/../../src"
TOP=tt_um_barsat_pe_chip
RTL="$SRC/pe_soc.v $SRC/sequencer.v $SRC/pifo.v $SRC/prog_mem_flop.v"
FAIL=0

# ---- benign, documented verilator waivers (generated-RTL artifacts only) ----
#   UNUSEDSIGNAL : Yosys emits many dangling intermediate nets in the flattened
#                  sequencer/pifo netlists (opt did not prune named wires). No
#                  functional effect -- the source modules already carry explicit
#                  `_unused = &{...}` sinks for the real top-level spares.
#   WIDTHTRUNC   : Yosys codegen idiom `assign x = ! multibit` (logical-NOT of a
#                  vector == reduce-nor). Semantics are well-defined (x = (v==0));
#                  the 1-bit LHS is exactly what is intended.
#   CASEOVERLAP  : Yosys one-hot priority mux emitted as `casez (...) // parallel_case`
#                  written in priority order (first match wins). Overlap is the
#                  intended priority encoding, not a real ambiguity.
#   DECLFILENAME : file name != module name (pe_soc.v -> tt_um_barsat_pe_chip,
#                  prog_mem_flop.v -> prog_mem). Cosmetic.
WAIVERS="-Wno-UNUSEDSIGNAL -Wno-WIDTHTRUNC -Wno-CASEOVERLAP -Wno-DECLFILENAME"

echo "============================================================"
echo "[1/2] verilator --lint-only -Wall  (benign classes waived)"
echo "============================================================"
# First: full -Wall census (informational) -- how many of each class exist.
echo "-- full -Wall census (informational):"
verilator --lint-only -Wall --top-module "$TOP" $RTL 2>&1 \
  | grep -oE '%Warning-[A-Z]+|%Error[^:]*' | sort | uniq -c | sort -rn \
  | sed 's/^/     /'

echo "-- lint with documented waivers applied (must be empty):"
LINT_OUT="$(verilator --lint-only -Wall $WAIVERS --top-module "$TOP" $RTL 2>&1)"
LINT_RC=$?
REAL="$(printf '%s\n' "$LINT_OUT" | grep -E '%Warning|%Error' || true)"
if [ -n "$REAL" ]; then
  echo "   !! REAL (non-waived) lint violations found:"
  printf '%s\n' "$REAL" | sed 's/^/     /'
  FAIL=1
else
  echo "   OK: 0 real violations (only the 4 documented benign classes waived)."
fi
[ $LINT_RC -ne 0 ] && { echo "   !! verilator exited $LINT_RC"; FAIL=1; }

echo
echo "============================================================"
echo "[2/2] yosys single-clock check"
echo "============================================================"
FLAT="$HERE/_flat.v"
yosys -q -p "
  read_verilog $RTL
  hierarchy -top $TOP -check
  proc
  flatten
  opt -purge
  check -assert
  write_verilog -noattr $FLAT
" 2> "$HERE/_yosys.err"
YRC=$?
if [ $YRC -ne 0 ]; then
  echo "   !! yosys hierarchy/proc/check failed:"
  sed 's/^/     /' "$HERE/_yosys.err"
  FAIL=1
else
  echo "   OK: hierarchy/proc/check -assert passed (no structural errors, no inferred latches)."
fi

# Exactly one clock net, no negedge, clk is a primary input (not gated/generated).
if [ -f "$FLAT" ]; then
  CLKS="$(grep -oE 'posedge [A-Za-z0-9_]+' "$FLAT" | awk '{print $2}' | sort -u)"
  NCLK="$(printf '%s\n' "$CLKS" | grep -c .)"
  NNEG="$(grep -c 'negedge' "$FLAT")"
  echo "   distinct posedge clock net(s): [$CLKS]   count=$NCLK"
  echo "   negedge-triggered flops       : $NNEG"
  if [ "$NCLK" = "1" ] && [ "$CLKS" = "clk" ] && [ "$NNEG" = "0" ]; then
    if grep -qE '^\s*input\s+clk\s*;' "$FLAT"; then
      echo "   OK: single clock 'clk', a primary input -> no gated/generated/derived clock."
    else
      echo "   !! 'clk' is not a primary input port (possible generated clock)"; FAIL=1
    fi
  else
    echo "   !! expected exactly one clock net 'clk' and zero negedge flops"; FAIL=1
  fi
fi

echo
echo "============================================================"
echo "CDC structural note (input synchronizers; see README.md)"
echo "============================================================"
echo "   uio_in raw fan-out (expect ONLY the pin_s1 synchronizer feed):"
grep -nE 'uio_in' "$SRC/pe_soc.v" | grep -v 'input  wire' | grep -v '// ' | sed 's/^/     /'

echo
if [ $FAIL -eq 0 ]; then
  echo "RESULT: A6 + F4 PASS  -- 0 real lint violations, single-clock confirmed."
else
  echo "RESULT: FAIL -- see messages above."
fi
exit $FAIL
