#!/usr/bin/env bash
# Independent from-spec IEEE-802.3 Manchester decode of the chip's 10BASE-T emission.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
export PATH="$ROOT/_opam/bin:$PATH"; source "$ROOT/local-flow/env.sh" >/dev/null 2>&1
iverilog -g2012 -DSIM -o /tmp/emit_flop.vvp rtl/sigrok_ext_emit_tb.v src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v 2>/dev/null || exit 1
pass=0; total=0
for pl in "55 D5 00" "55 D5 FF" "55 D5 3C" "55 D5 A3"; do
  total=$((total+1))
  nw=$(python3 -I test/manchester_ind/gen_manch_param.py /tmp/m.hex ${=pl} 2>/dev/null || python3 -I - "$pl" <<'PY'
import sys
T=20;PIN=0
def SET(p,h,d):return (1<<28)|(p<<24)|((1 if h else 0)<<16)|(d&0xFFFF)
def bits(b):return[(b>>i)&1 for i in range(8)]
frame=[int(x,16) for x in sys.argv[1].split()]
prog=[]
for by in frame:
  for bt in bits(by): prog += ([SET(PIN,1,T),SET(PIN,0,T)] if bt==0 else [SET(PIN,0,T),SET(PIN,1,T)])
prog.append(SET(PIN,0,T))
open("/tmp/m.hex","w").write("".join("%08x\n"%w for w in prog)); print(len(prog))
PY
)
  ( cd /tmp && vvp /tmp/emit_flop.vvp +PROG=/tmp/m.hex +NWORDS=$nw +RUNCYC=4000 >/dev/null 2>&1 )
  python3 -I test/manchester_ind/decode_manch.py /tmp/sigrok_ext_dump.vcd ${=pl} >/dev/null 2>&1 \
    && { echo "  PASS [$pl]"; pass=$((pass+1)); } || echo "  FAIL [$pl]"
done
echo "Manchester independent IEEE decode: $pass/$total PASS"
[ "$pass" = "$total" ] || exit 1
