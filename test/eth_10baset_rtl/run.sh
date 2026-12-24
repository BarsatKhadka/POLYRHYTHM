#!/usr/bin/env bash
# run.sh -- 10BASE-T Manchester emit + RX edge-timestamp clock-recovery on the real
# SoC. One firmware emits a Manchester frame on uo_out[0] and, in the same run,
# TSTAMPs each looped-back edge (uio_in[0]); the TB wires the loopback, reads the
# timestamps over the A4 parallel port, recovers T=min-interval + phase and
# Manchester-decodes (genuine RX clock recovery), asserting recovered == sent.
#
# HT_LIST sweeps ticks/half-bit. At 60 MHz (HALFP_PS=8333): HT=3 == 50 ns == true
# 10BASE-T. NOTE the honest capture-rate limit: the A3 edge unit is SINGLE-ARMED,
# so each edge costs a TSTAMP+WAITPIN re-arm loop (~10 cycles); edges spaced below
# that floor collapse to a uniform cadence and the 1T/2T Manchester distinction is
# lost. The round-trip therefore closes on RTL only for HT >= ~10 ticks (relaxed
# Manchester); at HT=3 (true 10BASE-T) it does NOT (reported, not hidden). The
# model self-check (dune) recovers the payload at the true HT=3.
#
#   cd /Users/barsat/PE-Chip
#   source local-flow/env.sh ; export PATH=_opam/bin:$PATH
#   bash test/eth_10baset_rtl/run.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
export PATH="$ROOT/_opam/bin:$PATH"
source "$ROOT/local-flow/env.sh" >/dev/null 2>&1
IV=$(command -v iverilog); VVP=$(command -v vvp)
GEN=test/eth_10baset_rtl
TB=rtl/pe_soc_eth10baset_loopback_tb.v
SRC="src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v"
HALFP=${HALFP_PS:-8333}
HT_LIST=${HT_LIST:-"3 10 12"}

echo "=== 0. model self-check at the TRUE 10BASE-T half-bit (HT=3) ==="
dune exec ./$GEN/gen.exe -- "$GEN" 3 || exit 1
echo
echo "=== 1. compile RTL loopback TB (src/pe_soc.v) ==="
$IV -g2012 -DSIM -o /tmp/eth.vvp $TB $SRC 2>/tmp/eth.log \
  || { echo "compile FAIL"; cat /tmp/eth.log; exit 1; }
for ht in $HT_LIST; do
  dune exec ./$GEN/gen.exe -- "/tmp/ethrx_$ht" "$ht" >/dev/null 2>&1 || { mkdir -p /tmp/ethrx_$ht; dune exec ./$GEN/gen.exe -- "/tmp/ethrx_$ht" "$ht" >/dev/null; }
  pass=0; total=0
  while read name nwords nbits nedges idle exp; do
    total=$((total+1))
    r=$($VVP /tmp/eth.vvp +PROG=/tmp/ethrx_$ht/$name.hex +NWORDS=$nwords +NBITS=$nbits \
          +NEDGES=$nedges +IDLE=$idle +EXP=$exp +HALFP_PS=$HALFP 2>&1 | grep -c "TB_RESULT PASS")
    pass=$((pass+r))
  done < /tmp/ethrx_$ht/manifest.txt
  halfbit_ns=$(awk "BEGIN{printf \"%.1f\", $ht*$HALFP*2/1000}")
  echo "  HT=$ht ticks (= $halfbit_ns ns half-bit @ this clock): $pass/$total RTL round-trips PASS"
done
echo
echo "HONEST: HT=3 is the true 10BASE-T 50 ns half-bit; on-RTL RX capture closes only"
echo "for HT >= ~10 (single-armed-unit re-arm floor). TX at HT=3 works (test/eth_10baset_tx)."
