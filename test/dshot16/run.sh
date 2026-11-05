#!/usr/bin/env bash
# Independent from-spec DShot-16 decode of the chip's emission (full 16b frame + CRC).
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
export PATH="$ROOT/_opam/bin:$PATH"; source "$ROOT/local-flow/env.sh" >/dev/null 2>&1
python3 -I test/dshot16/gen_dshot16.py test/dshot16 >/dev/null || exit 1
iverilog -g2012 -DSIM -o /tmp/emit_flop.vvp rtl/sigrok_ext_emit_tb.v src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v 2>/dev/null || exit 1
pass=0; total=0
while read name nwords thr tel frame; do
  [ -z "$name" ] && continue; total=$((total+1))
  ( cd /tmp && vvp /tmp/emit_flop.vvp +PROG="$ROOT/test/dshot16/$name.hex" +NWORDS=$nwords +RUNCYC=4000 >/dev/null 2>&1 )
  python3 -I test/dshot16/decode_dshot16.py /tmp/sigrok_ext_dump.vcd "$thr" "$tel" >/dev/null 2>&1 \
    && { echo "  PASS $name (t=$thr tel=$tel frame=0x$frame, CRC verified)"; pass=$((pass+1)); } \
    || echo "  FAIL $name"
done < test/dshot16/manifest.txt
echo "DShot-16 independent from-spec decode: $pass/$total PASS"
[ "$pass" = "$total" ] || exit 1
