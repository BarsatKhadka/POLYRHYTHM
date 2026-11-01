#!/usr/bin/env bash
# =============================================================================
# xprop.sh  --  PE-Chip clause A7 + E3  (X-propagation / reset-from-any-state)
#
# Compiles the chip + xprop_tb.v with Icarus Verilog, WITHOUT -DSIM, so every
# flop (and the no-reset program memory) powers up at X. The testbench then:
#   A7a  checks the chip really starts from X and reaches a defined idle state
#        (started=0, tb=0, pins=0, queue empty) after synchronous reset;
#   E3   loads firmware (load-before-run), runs, and asserts uo_out never
#        carries x/z during the run;
#   A7b  decodes the emitted byte with an independent UART receiver == 0x55.
#
# Usage:   source ../../local-flow/env.sh   # once, for iverilog
#          ./xprop.sh
# Exit 0 = all checks pass.
# =============================================================================
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/../../src"
OUT="$HERE/_xprop.vvp"
LOG="$HERE/_xprop.log"

# NOTE: no -DSIM  ->  prog_mem stays X until loaded; regs power up X.
iverilog -g2012 -o "$OUT" \
    -s xprop_tb \
    "$HERE/xprop_tb.v" \
    "$SRC/pe_soc.v" "$SRC/sequencer.v" "$SRC/pifo.v" "$SRC/prog_mem_flop.v"
RC=$?
if [ $RC -ne 0 ]; then echo "iverilog compile failed ($RC)"; exit $RC; fi

vvp "$OUT" | tee "$LOG"
# verdict comes from the testbench's printed RESULT line
grep -q "XPROP RESULT: A7 + E3 PASS" "$LOG"
exit $?
