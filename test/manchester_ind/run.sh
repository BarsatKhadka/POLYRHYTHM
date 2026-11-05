#!/usr/bin/env bash
# INDEPENDENT from-spec IEEE-802.3 Manchester decode of the chip's 10BASE-T emission.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
export PATH="$ROOT/_opam/bin:$PATH"; source "$ROOT/local-flow/env.sh" >/dev/null 2>&1
iverilog -g2012 -DSIM -o /tmp/emit_flop.vvp rtl/sigrok_ext_emit_tb.v src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v 2>/dev/null || exit 1
pass=0; total=0
for pl in "55 D5 A3" "55 D5 00" "55 D5 FF" "55 D5 3C"; do
  total=$((total+1))
  python3 -I test/manchester_ind/gen_manch.py test/manchester_ind $pl >/dev/null 2>&1
  NW=$(grep -c . test/manchester_ind/manch.hex)
  ( cd /tmp && vvp /tmp/emit_flop.vvp +PROG="$ROOT/test/manchester_ind/manch.hex" +NWORDS=$NW +RUNCYC=4000 >/dev/null 2>&1 )
  python3 -I test/manchester_ind/decode_manch.py /tmp/sigrok_ext_dump.vcd $pl >/dev/null 2>&1 \
    && { echo "  PASS [$pl]"; pass=$((pass+1)); } || echo "  FAIL [$pl]"
done
echo "Manchester independent IEEE decode: $pass/$total PASS"
[ "$pass" = "$total" ] || exit 1
