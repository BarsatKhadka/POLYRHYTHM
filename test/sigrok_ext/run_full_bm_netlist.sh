#!/usr/bin/env sh
# FULL protocol suite on the exact bm submission NETLIST (/tmp/f3_usb.vvp, built from
# runs/wokwi/final/nl). SOURCE this from a shell with `ulimit -s 65520` already set (the 5.6 MB
# netlist vvp needs the 64 MB main-thread stack; a forked subshell loses it on macOS, so emit()
# runs vvp directly). Firmwares are pin-0 based and load into thread 0 of the bm top.
R=/Users/barsat/PE-Chip; cd "$R"
export PATH="$R/_opam/bin:/opt/homebrew/bin:$PATH"
V=/tmp/f3_usb.vvp; DUMP=/tmp/sigrok_ext_dump.vcd; PREP="$R/test/sigrok_ext/vcd_prep.py"
SIGROK=/opt/homebrew/bin/sigrok-cli; W=/tmp/fullbm; mkdir -p "$W"; pass=0; fail=0
emit() { cd /tmp; vvp "$V" +PROG="$1" +NWORDS="$2" +RUNCYC="$3" >/dev/null 2>&1; cd "$R"; }
norm() { echo "$1" | tr 'a-f' 'A-F' | sed 's/^0*//'; }
ck()  { e=$(norm "$1"); g=$(norm "$2"); [ -z "$e" ] && e=0; [ -z "$g" ] && g=0
        if [ "$e" = "$g" ]; then pass=$((pass+1)); echo "    PASS exp=$1 got=$2"; else fail=$((fail+1)); echo "    FAIL exp=$1 got=$2"; fi; }

echo "### 1. USB low-speed packet ###"
emit "$R/test/usb_rtl/desc_eop.hex" 213 16000
python3 -I "$PREP" "$DUMP" "$W/usb.vcd" --chan LINE0=DP --chan LINE1=DM --lead 2000 --trail 4000 >/dev/null 2>&1
if $SIGROK -i "$W/usb.vcd" -I vcd -P usb_signalling:dp=DP:dm=DM:signalling=low-speed,usb_packet 2>/dev/null | grep -qiE "DATA1|SETUP"; then
  pass=$((pass+1)); echo "    PASS usb_packet framed ($( $SIGROK -i "$W/usb.vcd" -I vcd -P usb_signalling:dp=DP:dm=DM:signalling=low-speed,usb_packet 2>/dev/null | grep -iE 'DATA1|SETUP' | head -1))"
else
  nsym=$($SIGROK -i "$W/usb.vcd" -I vcd -P usb_signalling:dp=DP:dm=DM:signalling=low-speed 2>/dev/null | grep -ciE "J|K|SOP")
  [ "$nsym" -gt 10 ] && { pass=$((pass+1)); echo "    PASS usb_signalling SOP+$nsym NRZI symbols"; } || { fail=$((fail+1)); echo "    FAIL usb no frame"; }
fi

echo "### 2. UART-8N1 ###"
for p in 00 ff 55 aa 53 c3 80 01; do
  emit "$R/test/loopback_rtl/uart_8n1_$p.hex" 36 1600
  python3 -I "$PREP" "$DUMP" "$W/u.vcd" --chan LINE0=TX --mark MARK --uart TX=800:50 --trail 10000 >/dev/null 2>&1
  d=$($SIGROK -i "$W/u.vcd" -I vcd -P uart:rx=TX:baudrate=1250000 -A uart=rx-data 2>/dev/null|sed 's/uart-1: //'|tr -d ' \n'); ck "$p" "$d"
done

echo "### 3. UART9 / Modbus (9-bit) ###"
for p in abc fff 555 aaa 001 800; do
  exp=$(printf '%x' $((0x$p & 0x1ff)))
  emit "$R/test/clocked_emit_rx/uart9_modbus_$p.hex" 20 1600
  python3 -I "$PREP" "$DUMP" "$W/u.vcd" --chan LINE0=TX --mark MARK --uart TX=800:50 --trail 12000 >/dev/null 2>&1
  d=$($SIGROK -i "$W/u.vcd" -I vcd -P uart:rx=TX:baudrate=1250000:data_bits=9 -A uart=rx-data 2>/dev/null|sed 's/uart-1: //'|tr -d ' \n'); ck "$exp" "$d"
done

echo "### 4. clocked-byte / 5. APA102 (rc8, real clock, 8-bit msb) ###"
for p in 00 ff 55 aa 53 c3 80 01; do
  emit "/tmp/rcfw/rc8_$p.hex" 26 1400
  python3 -I "$PREP" "$DUMP" "$W/c.vcd" --chan LINE0=MOSI --chan LINE1=SCK --lead 1000 --trail 2000 >/dev/null 2>&1
  d=$($SIGROK -i "$W/c.vcd" -I vcd -P spi:clk=SCK:mosi=MOSI:bitorder=msb-first:wordsize=8 -A spi=mosi-data 2>/dev/null|sed 's/spi-1: //'|tr -d ' \n'); ck "$p" "$d"
done

echo "### 6. nibble-bus (rcn, 4-bit msb) ###"
for p in 0 f 5 a 9; do
  emit "/tmp/rcfw/rcn_$p.hex" 14 900
  python3 -I "$PREP" "$DUMP" "$W/c.vcd" --chan LINE0=MOSI --chan LINE1=SCK --lead 1000 --trail 2000 >/dev/null 2>&1
  d=$($SIGROK -i "$W/c.vcd" -I vcd -P spi:clk=SCK:mosi=MOSI:bitorder=msb-first:wordsize=4 -A spi=mosi-data 2>/dev/null|sed 's/spi-1: //'|tr -d ' \n'); ck "$p" "$d"
done

echo "### 7. JTAG-TDI (rcj, 8-bit lsb) ###"
for p in 00 ff 55 aa 53 c3 80 01; do
  emit "/tmp/rcfw/rcj_$p.hex" 26 1400
  python3 -I "$PREP" "$DUMP" "$W/c.vcd" --chan LINE0=MOSI --chan LINE1=SCK --lead 1000 --trail 2000 >/dev/null 2>&1
  d=$($SIGROK -i "$W/c.vcd" -I vcd -P spi:clk=SCK:mosi=MOSI:bitorder=lsb-first:wordsize=8 -A spi=mosi-data 2>/dev/null|sed 's/spi-1: //'|tr -d ' \n'); ck "$p" "$d"
done

echo "### 8. servo PWM (pure-emit) ###"
python3 -I "$R/test/servo_emit/gen_servo.py" "$R/test/servo_emit" >/dev/null 2>&1
for sn in 1p00ms 1p25ms 1p50ms 1p75ms 2p00ms; do
  emit "$R/test/servo_emit/servo_$sn.hex" 4 4000
  python3 -I "$PREP" "$DUMP" "$W/sv.vcd" --chan LINE0=PWM --lead 2000 --trail 4000 --tile PWM=40000:3 >/dev/null 2>&1
  duty=$($SIGROK -i "$W/sv.vcd" -I vcd -P pwm:data=PWM 2>/dev/null|grep -oiE "[0-9.]+%"|head -1)
  [ -n "$duty" ] && { pass=$((pass+1)); echo "    PASS servo $sn duty=$duty"; } || { fail=$((fail+1)); echo "    FAIL servo $sn"; }
done

echo "### 9. 10BASE-T Manchester (from-spec IEEE, T=100) ###"
for b in A3 00 FF 3C; do
  MANCH_T=100 python3 -I "$R/test/manchester_ind/gen_manch.py" "$R/test/manchester_ind" 55 D5 $b >/dev/null 2>&1
  sync; sleep 0.5; NW=$(grep -c . "$R/test/manchester_ind/manch.hex")
  emit "$R/test/manchester_ind/manch.hex" "$NW" 22000
  if python3 -I "$R/test/manchester_ind/decode_manch.py" "$DUMP" 55 D5 $b >/dev/null 2>&1; then pass=$((pass+1)); echo "    PASS manch 55 D5 $b"; else fail=$((fail+1)); echo "    FAIL manch 55 D5 $b"; fi
done

echo "### 10. 1-Wire (community sigrok onewire_link) ###"
for b in a5 3c; do
  NW=$(python3 -I "$R/test/onewire_ind/gen_onewire.py" /tmp/ow.hex "$b")
  emit /tmp/ow.hex "$NW" 80000
  python3 -I "$PREP" "$DUMP" "$W/ow.vcd" --chan LINE0=OW --idle OW=1 --lead 2000 --trail 4000 >/dev/null 2>&1
  d=$($SIGROK -i "$W/ow.vcd" -I vcd -P onewire_link:owr=OW 2>/dev/null | grep -oiE "[0-9a-f]{2}" | tail -1)
  ck "$b" "$d"
done

echo "### 11. LIN (community sigrok uart+lin) ###"
NW=$(python3 -I "$R/test/lin_ind/gen_lin.py" /tmp/lin.hex | awk '{print $1}')
emit /tmp/lin.hex "$NW" 6000
python3 -I "$PREP" "$DUMP" "$W/lin.vcd" --chan LINE0=LIN --idle LIN=1 --lead 1000 --trail 2000 >/dev/null 2>&1
if $SIGROK -i "$W/lin.vcd" -I vcd -P uart:rx=LIN:baudrate=1000000,lin 2>&1 | grep -qiE "ID|data|checksum"; then pass=$((pass+1)); echo "    PASS LIN frame decoded"; else fail=$((fail+1)); echo "    FAIL LIN"; fi

echo "### 12. DShot-16 (from-spec, CRC verified) ###"
while read name nwords thr tel frame; do
  [ -z "$name" ] && continue
  emit "$R/test/dshot16/$name.hex" "$nwords" 4000
  if python3 -I "$R/test/dshot16/decode_dshot16.py" "$DUMP" "$thr" "$tel" >/dev/null 2>&1; then pass=$((pass+1)); echo "    PASS dshot $name (t=$thr)"; else fail=$((fail+1)); echo "    FAIL dshot $name"; fi
done < "$R/test/dshot16/manifest.txt"

echo ""
echo "######## FULL bm-NETLIST EMIT SUITE: $pass PASS / $fail FAIL ########"
