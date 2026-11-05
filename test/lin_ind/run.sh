#!/usr/bin/env bash
# INDEPENDENT LIN decode: chip drives a real idle-high LIN frame (break+sync+PID+data+
# checksum) on uo_out[0]; sigrok's COMMUNITY uart+lin decoders recover the frame.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
export PATH="$ROOT/_opam/bin:$PATH"; source "$ROOT/local-flow/env.sh" >/dev/null 2>&1
SIGROK=/opt/homebrew/bin/sigrok-cli
iverilog -g2012 -DSIM -o /tmp/emit_flop.vvp rtl/sigrok_ext_emit_tb.v src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v 2>/dev/null || exit 1
NW=$(python3 -I test/lin_ind/gen_lin.py /tmp/lin.hex | awk '{print $1}')
( cd /tmp && vvp /tmp/emit_flop.vvp +PROG=/tmp/lin.hex +NWORDS=$NW +RUNCYC=6000 >/dev/null 2>&1 )
python3 -I test/sigrok_ext/vcd_prep.py /tmp/sigrok_ext_dump.vcd /tmp/lin.vcd --chan LINE0=LIN --idle LIN=1 --lead 1000 --trail 2000 >/dev/null 2>&1
out=$($SIGROK -i /tmp/lin.vcd -I vcd -P uart:rx=LIN:baudrate=1000000,lin 2>&1)
echo "$out" | grep -aiE "sync|ID:|Data:|Checksum"
if echo "$out" | grep -q "ID: 10" && echo "$out" | grep -q "Data: 0x01" && ! echo "$out" | grep -q "Checksum invalid"; then
  echo "LIN independent (community sigrok uart+lin) decode: PASS (ID+data+valid checksum)"
else echo "LIN: FAIL"; exit 1; fi
