#!/usr/bin/env bash
# INDEPENDENT 1-Wire decode: the chip emits a real-timed 1-Wire reset + byte on uo_out[0];
# sigrok's COMMUNITY onewire_link/onewire_network decoders recover the byte. Third-party.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
export PATH="$ROOT/_opam/bin:$PATH"; source "$ROOT/local-flow/env.sh" >/dev/null 2>&1
SIGROK=/opt/homebrew/bin/sigrok-cli; PREP="$ROOT/test/sigrok_ext/vcd_prep.py"; W=/tmp/oww; mkdir -p "$W"
iverilog -g2012 -DSIM -o /tmp/emit_flop.vvp rtl/sigrok_ext_emit_tb.v src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v 2>/dev/null || exit 1
pass=0; total=0
for b in A5 3C 00 FF; do
  total=$((total+1))
  NW=$(python3 -I test/onewire_ind/gen_onewire.py /tmp/ow.hex "$b")
  ( cd /tmp && vvp /tmp/emit_flop.vvp +PROG=/tmp/ow.hex +NWORDS=$NW +RUNCYC=80000 >/dev/null 2>&1 )
  python3 -I "$PREP" /tmp/sigrok_ext_dump.vcd "$W/ow.vcd" --chan LINE0=OWR --idle OWR=1 --lead 2000 --trail 2000 >/dev/null 2>&1
  bits=$($SIGROK -i "$W/ow.vcd" -I vcd -P onewire_link:owr=OWR 2>&1 | grep -aoE "Bit: [01]" | awk '{printf $2}')
  # reconstruct byte LSB-first
  got=$(python3 -I -c "b='$bits'; print('%02X'%sum((int(c)<<i) for i,c in enumerate(b[:8])) if len(b)>=8 else 'XX')")
  if [ "$got" = "$b" ]; then echo "  PASS 0x$b -> sigrok onewire recovered 0x$got"; pass=$((pass+1)); else echo "  FAIL 0x$b -> 0x$got (bits=$bits)"; fi
done
echo "1-Wire independent (community sigrok) decode: $pass/$total PASS"
[ "$pass" = "$total" ] || exit 1
