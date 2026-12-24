#!/usr/bin/env bash
# run.sh -- low-speed USB on the REAL hardened SoC RTL.
#
# Builds the two USB firmwares (test/usb_rtl/gen.ml: a SETUP token to addr 0x0A and
# the device's first 8-byte GET_DESCRIPTOR DATA1 reply), runs each on the real
# integrated chip (src/pe_soc.v + sequencer + PIFO, 512-word SRAM program memory),
# with rtl/pe_soc_usb_tb.v as the host model on the pins, and checks the recovered
# USB line == emitted. Then runs the certified-turnaround tool.
#
#   cd /Users/barsat/PE-Chip
#   source local-flow/env.sh ; export PATH=_opam/bin:$PATH
#   bash test/usb_rtl/run.sh
#
# Nothing under src/ is modified; all build artefacts go to /tmp.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
export PATH="$ROOT/_opam/bin:$PATH"
source "$ROOT/local-flow/env.sh" >/dev/null 2>&1
IV=$(command -v iverilog); VVP=$(command -v vvp)
GEN=test/usb_rtl
# 512-word SRAM program memory (full USB packet is > the 64-word flop prog-mem)
SRC="src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_sram.v rtl/sram_behav_sim.v"
pass=0; total=0

echo "=== 0. build + model self-check the USB firmwares ==="
dune exec ./$GEN/gen.exe -- "$GEN" || exit 1
echo

echo "=== 1. USB on the real SoC RTL (host model reads D+/D- off the pins) ==="
$IV -g2012 -DSIM -o /tmp/usb_rtl.vvp rtl/pe_soc_usb_tb.v $SRC 2>/tmp/usb_rtl.log \
  || { echo "RTL compile FAIL"; cat /tmp/usb_rtl.log; exit 1; }
while read name nwords nsamp nexp period; do
  total=$((total+1))
  r=$($VVP /tmp/usb_rtl.vvp +PROG=$GEN/$name.hex +NWORDS=$nwords +NSAMP=$nsamp \
        +EXP=$GEN/$name.exp +NEXP=$nexp +P=$period 2>&1 | grep -E "TB_RESULT" | head -1)
  echo "  [RTL] $name : $r"
  echo "$r" | grep -q "TB_RESULT PASS" && pass=$((pass+1))
done < $GEN/manifest.txt
echo

echo "=== 2. CERTIFIED low-speed-USB turnaround deadline ==="
dune exec ./$GEN/usb_turnaround.exe || { echo "turnaround certification FAILED"; exit 1; }
echo

echo "=== USB-on-RTL result: $pass/$total firmwares recovered on the real chip ==="
[ "$pass" = "$total" ] && [ "$total" -gt 0 ] \
  && echo "USB: SETUP-token + 8-byte GET_DESCRIPTOR enumeration round-trips on the real SoC RTL." \
  || { echo "USB: a run FAILED -- investigate."; exit 1; }
