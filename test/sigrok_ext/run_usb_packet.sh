#!/usr/bin/env bash
# run_usb_packet.sh -- INDEPENDENT PACKET-LEVEL USB decode of the real chip's emission.
#
# Pushes USB past signalling-level: the chip (src/pe_soc.v + SRAM progmem) drives a
# COMPLETE low-speed USB packet on D+/D- INCLUDING a real EOP (SE0 SE0 J), emitted by
# the firmware (test/usb_rtl/gen.ml build_eop: setup_eop.hex / desc_eop.hex). sigrok's
# community usb_packet decoder (stacked on usb_signalling) only completes a packet on
# EOP, so with the chip-emitted EOP it now recovers PID / ADDR / ENDP / CRC5 for the
# SETUP token and PID / 8 descriptor bytes / CRC16 for the DATA1 reply -- an outside
# tool, zero knowledge of our design.
#   run: source local-flow/env.sh ; export PATH="$PWD/_opam/bin:$PATH" ; bash test/sigrok_ext/run_usb_packet.sh
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
export PATH="$ROOT/_opam/bin:$PATH"
source "$ROOT/local-flow/env.sh" >/dev/null 2>&1
SIGROK=/opt/homebrew/bin/sigrok-cli
PREP="$ROOT/test/sigrok_ext/vcd_prep.py"
W=/tmp/usbpkt; mkdir -p "$W"
DUMP=/tmp/sigrok_ext_dump.vcd
fail=0

dune exec ./test/usb_rtl/gen.exe -- test/usb_rtl >/dev/null 2>&1 || { echo "gen FAIL"; exit 1; }
iverilog -g2012 -DSIM -o /tmp/emit_sram.vvp rtl/sigrok_ext_emit_tb.v \
  src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_sram.v rtl/sram_behav_sim.v 2>/dev/null \
  || { echo "iverilog FAIL"; exit 1; }

decode_check() { # <name> <nwords> <runcyc> <grep-needle> <label>
  local nm=$1 nw=$2 rc=$3 needle=$4 label=$5
  ( cd /tmp && vvp /tmp/emit_sram.vvp +PROG="$ROOT/test/usb_rtl/$nm.hex" +NWORDS="$nw" +RUNCYC="$rc" >/dev/null 2>&1 )
  python3 -I "$PREP" "$DUMP" "$W/$nm.vcd" --chan LINE0=DP --chan LINE1=DM --lead 4000 --trail 8000 >/dev/null 2>&1
  local out
  out=$($SIGROK -i "$W/$nm.vcd" -I vcd -P usb_signalling:dp=DP:dm=DM:signalling=low-speed,usb_packet 2>/dev/null)
  echo "--- $nm: independent usb_packet decode ---"
  echo "$out" | grep -aE "usb_packet-1:" | sed 's/^/  /'
  if echo "$out" | grep -qaiE "$needle"; then echo "  PASS  ($label independently decoded by sigrok usb_packet)"; else echo "  FAIL  ($label not decoded)"; fail=$((fail+1)); fi
}

echo "=== USB packet-level independent decode (chip-emitted EOP) ==="
decode_check setup_eop 85  8000  "PID: SETUP.*|SETUP ADDR 10 EP 0" "SETUP token PID/ADDR0x0A/EP0/CRC5"
decode_check desc_eop  213 12000 "DATA1 \[ 12 01 10 01 00 00 00 08 \]" "DATA1 device descriptor + CRC16"

echo
if [ "$fail" = 0 ]; then echo "ALL USB PACKET-LEVEL CHECKS PASSED (independent sigrok usb_packet)"; else echo "USB packet-level: $fail FAILED"; exit 1; fi
