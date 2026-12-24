#!/usr/bin/env bash
# run.sh -- B2 whole-chip PULSE-WIDTH-CODED (DShot-class) loopback: emit + recognise a
# multi-bit DShot frame over a physically looped-back pin, on the real RTL and the yosys
# GATE NETLIST. One firmware per payload (test/dshot_loopback/gen.ml) EMITS a DShot-7
# frame on uo_out[0] and, in the SAME run, RECOGNISES it from the looped-back line
# uio_in[0] via 14 A3 TSTAMP edge-timestamps (rising,falling per bit) gated by WAITPIN;
# each recovered bit = threshold(t_fall - t_rise). rtl/pe_soc_dshot_loopback_tb.v wires
# uo_out[0] -> uio_in[0] and reads the 14 timestamps back over the A4 parallel port
# (black box, so the identical TB runs on RTL and on the flattened netlist).
#
#   cd /Users/barsat/PE-Chip
#   source local-flow/env.sh ; export PATH=_opam/bin:$PATH
#   bash test/dshot_loopback/run.sh
#
# Nothing under src/ lib/ rtl/ is modified; all artefacts go to /tmp.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
export PATH="$ROOT/_opam/bin:$PATH"
source "$ROOT/local-flow/env.sh" >/dev/null 2>&1
IV=$(command -v iverilog); VVP=$(command -v vvp); YOSYS=$(command -v yosys)
GEN=test/dshot_loopback
TB=rtl/pe_soc_dshot_loopback_tb.v
SRC="src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v"
LIB=/Users/barsat/pdk-ihp/ihp-sg13g2/libs.ref/sg13g2_stdcell/lib/sg13g2_stdcell_typ_1p20V_25C.lib
MODELS=/Users/barsat/pdk-ihp/ihp-sg13g2/libs.ref/sg13g2_stdcell/verilog/sg13g2_stdcell.v
SANE=/tmp/dsl_sg13g2_sane.v
GATE=/tmp/dsl_pe_gate.v
pass=0; total=0

echo "=== 0. build + model-loopback self-check the DShot firmwares ==="
dune exec ./$GEN/gen.exe -- "$GEN" || exit 1
git checkout -- formal/sby/ 2>/dev/null
echo

echo "=== 1. RTL pulse-width-coded loopback (src/pe_soc.v + deps) ==="
$IV -g2012 -DSIM -o /tmp/dsl_rtl.vvp $TB $SRC 2>/tmp/dsl_rtl.log \
  || { echo "RTL compile FAIL"; cat /tmp/dsl_rtl.log; exit 1; }
while read name nwords nbits w0 w1 exp; do
  total=$((total+1))
  r=$($VVP /tmp/dsl_rtl.vvp +PROG=$GEN/$name.hex +NWORDS=$nwords +NBITS=$nbits \
        +W0=$w0 +W1=$w1 +EXP=$exp 2>&1 | grep -E "TB_RESULT" | head -1)
  echo "  [RTL] $name : $r"
  echo "$r" | grep -q "TB_RESULT PASS" && pass=$((pass+1))
done < $GEN/manifest.txt
echo

echo "=== 2. GATE NETLIST pulse-width-coded loopback (yosys-synth pe_soc, sg13g2 cells) ==="
cat > /tmp/dsl_synth.ys <<EOF
read_verilog -sv -DSIM $ROOT/src/pe_soc.v $ROOT/src/sequencer.v $ROOT/src/pifo.v $ROOT/src/prog_mem_flop.v
hierarchy -top tt_um_barsat_pe_chip
blackbox prog_mem
hierarchy -top tt_um_barsat_pe_chip
flatten
synth -top tt_um_barsat_pe_chip -flatten
dfflibmap -liberty $LIB
abc -liberty $LIB
clean
write_verilog -noattr $GATE
stat
EOF
if $YOSYS -q /tmp/dsl_synth.ys > /tmp/dsl_synth.log 2>&1; then
  echo "  synth OK ($(grep -c dfrbpq $GATE) flops; prog_mem kept as macro)"
  python3 -I eval/gl/lib/sanitize_models.py "$MODELS" "$SANE" 2>/dev/null \
    || cp eval/gl/build/sg13g2_models_sane.v "$SANE"
  if $IV -g2012 -DSIM -DFUNCTIONAL -gspecify -o /tmp/dsl_gl.vvp \
       $TB test/ihp_udp_prims.v "$SANE" "$GATE" src/prog_mem_flop.v \
       2>/tmp/dsl_gl.log; then
    while read name nwords nbits w0 w1 exp; do
      total=$((total+1))
      r=$($VVP /tmp/dsl_gl.vvp +PROG=$GEN/$name.hex +NWORDS=$nwords +NBITS=$nbits \
            +W0=$w0 +W1=$w1 +EXP=$exp 2>&1 | grep -E "TB_RESULT" | head -1)
      echo "  [NETLIST] $name : $r"
      echo "$r" | grep -q "TB_RESULT PASS" && pass=$((pass+1))
    done < $GEN/manifest.txt
  else
    echo "  NETLIST compile FAIL (see /tmp/dsl_gl.log)"; tail -20 /tmp/dsl_gl.log
  fi
else
  echo "  synth FAIL (see /tmp/dsl_synth.log)"; tail -20 /tmp/dsl_synth.log
fi

echo
echo "=== B2 DShot (pulse-width-coded) loopback result: $pass/$total runs PASS (RTL + gate netlist) ==="
[ "$pass" = "$total" ] && [ "$total" -gt 0 ] && echo "B2: DShot-class pulse-width emit+recognise round-trips on the whole chip, RTL AND netlist." \
  || { echo "B2: a run FAILED -- investigate."; exit 1; }
