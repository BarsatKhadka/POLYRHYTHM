#!/usr/bin/env bash
ulimit -s 65520 2>/dev/null || true   # vvp needs >8MB stack for the large GL netlist
# Full third-party protocol suite on the EXACT bm submission NETLIST (gate-level).
# Reuses the compiled bm-netlist emit vvp (/tmp/f3_usb.vvp = sigrok_ext_emit_bm_tb.v +
# runs/wokwi/final/nl + flop-init cells + SRAM behav). Timed protocols (UART/servo) use the
# same params as 2-phase (time base governs emission); clocked protocols use a REAL emitted
# clock (test/clocked_realclk) so sigrok self-aligns under the 3-phase fetch.
set -u
ROOT=/Users/barsat/PE-Chip; cd "$ROOT"
export PATH="$ROOT/_opam/bin:/opt/homebrew/bin:$PATH"; source "$ROOT/local-flow/env.sh" >/dev/null 2>&1
W=/tmp/bmsuite; mkdir -p "$W"; DUMP=/tmp/sigrok_ext_dump.vcd
PREP="$ROOT/test/sigrok_ext/vcd_prep.py"; SIGROK=/opt/homebrew/bin/sigrok-cli; V=/tmp/f3_usb.vvp
pass=0; fail=0
# NB: NO subshell. On this macOS host a forked `( ... )` subshell does not get the raised
# main-thread stack (even if it re-runs `ulimit`), so vvp segfaults on the 5.6 MB netlist.
# The script's top-level `ulimit -s 65520` (above) is in effect only when vvp is exec'd
# directly by this shell, so emit() cd's in place and restores cwd afterwards.
emit(){ cd /tmp; vvp $V +PROG="$1" +NWORDS="$2" +RUNCYC="$3" >/dev/null 2>&1; local rc=$?; cd "$ROOT"; return $rc; }
norm(){ echo "$1" | tr 'a-f' 'A-F' | sed 's/^0*//'; [ -z "$(echo $1|sed 's/^0*//')" ] && echo 0; }
ck(){ local e=$(norm "$1") d=$(norm "$2"); if [ "$e" = "$d" ]; then pass=$((pass+1)); else fail=$((fail+1)); echo "    FAIL exp=$1 got=$2"; fi; }

echo "### UART-8N1 (timed) ###"
for p in 00 ff 55 aa 53 c3 80 01; do
  emit "$ROOT/test/loopback_rtl/uart_8n1_$p.hex" 36 1600
  python3 -I "$PREP" "$DUMP" "$W/u.vcd" --chan LINE0=TX --mark MARK --uart TX=800:50 --trail 10000 >/dev/null 2>&1
  d=$($SIGROK -i "$W/u.vcd" -I vcd -P uart:rx=TX:baudrate=1250000 -A uart=rx-data 2>/dev/null|sed 's/uart-1: //'|tr -d ' \n'); ck "$p" "$d"
done; echo "  UART: $pass pass so far"

echo "### servo PWM (pure-emit, SET-delay; duty=position) ###"
# Pure-EMIT servo (test/servo_emit) -- NO WAITPIN loopback, so it does not hang on an emit-only
# bench. Time base governs the pulse edges, so it decodes identically under the 3-phase fetch.
python3 -I "$ROOT/test/servo_emit/gen_servo.py" "$ROOT/test/servo_emit" >/dev/null 2>&1
for sn in 1p00ms 1p25ms 1p50ms 1p75ms 2p00ms; do
  emit "$ROOT/test/servo_emit/servo_$sn.hex" 4 4000
  python3 -I "$PREP" "$DUMP" "$W/sv.vcd" --chan LINE0=PWM --lead 2000 --trail 4000 --tile PWM=40000:3 >/dev/null 2>&1
  duty=$($SIGROK -i "$W/sv.vcd" -I vcd -P pwm:data=PWM 2>/dev/null|grep -oiE "[0-9.]+%"|head -1)
  if [ -n "$duty" ]; then pass=$((pass+1)); echo "  servo $sn: duty=$duty"; else fail=$((fail+1)); echo "  servo $sn: FAIL no duty"; fi
done

echo "### 10BASE-T Manchester (pure SET-delay, from-spec IEEE decode) ###"
# Half-bit rescaled to T=100 (MANCH_T) so the 3-phase fetch keeps the dense double-edge queue
# fed -- the same time-base rescale as DShot THR 30->40.
# preamble 0x55 + SFD 0xD5 fixed; iterate the payload byte only (no multi-token word-split).
for b in A3 00 FF 3C; do
  MANCH_T=100 python3 -I "$ROOT/test/manchester_ind/gen_manch.py" "$ROOT/test/manchester_ind" 55 D5 $b >/dev/null 2>&1
  sync; sleep 0.5   # ensure $readmemh sees the fully-written hex (write-then-read flush)
  NW=$(grep -c . "$ROOT/test/manchester_ind/manch.hex")
  emit "$ROOT/test/manchester_ind/manch.hex" "$NW" 22000
  if python3 -I "$ROOT/test/manchester_ind/decode_manch.py" "$DUMP" 55 D5 $b >/dev/null 2>&1; then
    pass=$((pass+1)); echo "  manch [55 D5 $b]: PASS"
  else fail=$((fail+1)); echo "  manch [55 D5 $b]: FAIL"; fi
done

echo "### clocked byte (rc8, real clock, 8-bit msb) ###"
for p in 00 ff 55 aa 53 c3 80 01; do
  emit "/tmp/rcfw/rc8_$p.hex" 26 1400
  python3 -I "$PREP" "$DUMP" "$W/c.vcd" --chan LINE0=MOSI --chan LINE1=SCK --lead 1000 --trail 2000 >/dev/null 2>&1
  d=$($SIGROK -i "$W/c.vcd" -I vcd -P spi:clk=SCK:mosi=MOSI:bitorder=msb-first:wordsize=8 -A spi=mosi-data 2>/dev/null|sed 's/spi-1: //'|tr -d ' \n'); ck "$p" "$d"
done
echo "### nibble (rcn, real clock, 4-bit msb) ###"
for p in 0 f 5 a 9; do
  emit "/tmp/rcfw/rcn_$p.hex" 14 900
  python3 -I "$PREP" "$DUMP" "$W/c.vcd" --chan LINE0=MOSI --chan LINE1=SCK --lead 1000 --trail 2000 >/dev/null 2>&1
  d=$($SIGROK -i "$W/c.vcd" -I vcd -P spi:clk=SCK:mosi=MOSI:bitorder=msb-first:wordsize=4 -A spi=mosi-data 2>/dev/null|sed 's/spi-1: //'|tr -d ' \n'); ck "$p" "$d"
done
echo "### JTAG-TDI (rcj, real clock, 8-bit lsb) ###"
for p in 00 ff 55 aa 53 c3 80 01; do
  emit "/tmp/rcfw/rcj_$p.hex" 26 1400
  python3 -I "$PREP" "$DUMP" "$W/c.vcd" --chan LINE0=MOSI --chan LINE1=SCK --lead 1000 --trail 2000 >/dev/null 2>&1
  d=$($SIGROK -i "$W/c.vcd" -I vcd -P spi:clk=SCK:mosi=MOSI:bitorder=lsb-first:wordsize=8 -A spi=mosi-data 2>/dev/null|sed 's/spi-1: //'|tr -d ' \n'); ck "$p" "$d"
done
echo ""; echo "BM NETLIST PROTOCOL SUITE: $pass PASS / $fail FAIL (+ USB packet, 4-thread receive, CRC verb proven separately)"
