#!/usr/bin/env bash
# run.sh -- 10BASE-T Manchester TRANSMIT at the true 50 ns half-bit on the real SoC.
# The chip emits a [preamble 0x55 | SFD 0xD5 | payload] frame fragment Manchester-
# encoded on uo_out[0] as pure timed SETs on the HT-tick half-bit grid; the TB is an
# oscilloscope on the pin that measures the half-bit period and clock-recovers the
# frame back. Run at 60 MHz (+HALFP_PS=8333) so HT=3 ticks == 50 ns == 10BASE-T.
#
#   cd /Users/barsat/PE-Chip
#   source local-flow/env.sh ; export PATH=_opam/bin:$PATH
#   bash test/eth_10baset_tx/run.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
export PATH="$ROOT/_opam/bin:$PATH"
source "$ROOT/local-flow/env.sh" >/dev/null 2>&1
IV=$(command -v iverilog); VVP=$(command -v vvp)
GEN=test/eth_10baset_tx
TB=rtl/pe_soc_eth10baset_tx_tb.v
SRC="src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v"
HALFP=${HALFP_PS:-8333}   # 60 MHz default (16.67 ns period, HT=3 -> 50 ns half-bit)
pass=0; total=0

echo "=== 0. build TX firmwares (HT=3 half-bit) ==="
dune exec ./$GEN/gen.exe -- "$GEN" 3 || exit 1
echo
echo "=== 1. emit + measure on real RTL (src/pe_soc.v), clock @ HALFP_PS=$HALFP ==="
$IV -g2012 -DSIM -o /tmp/ethtx.vvp $TB $SRC 2>/tmp/ethtx.log \
  || { echo "compile FAIL"; cat /tmp/ethtx.log; exit 1; }
while read name nwords nhb idle b0 b1 b2; do
  total=$((total+1))
  r=$($VVP /tmp/ethtx.vvp +PROG=$GEN/$name.hex +NWORDS=$nwords +NHB=$nhb +IDLE=$idle \
        +B0=$b0 +B1=$b1 +B2=$b2 +HALFP_PS=$HALFP 2>&1 | grep -E "TB_TX|TB_RESULT")
  echo "  [$name] $r"
  echo "$r" | grep -q "TB_RESULT PASS" && pass=$((pass+1))
done < $GEN/manifest.txt
echo
echo "=== 10BASE-T TX result: $pass/$total frames emit at 50 ns half-bit + recover == sent ==="
[ "$pass" = "$total" ] && [ "$total" -gt 0 ] \
  || { echo "a TX run FAILED"; exit 1; }
