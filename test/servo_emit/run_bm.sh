#!/usr/bin/env bash
# Servo-PWM (pure-emit) + 10BASE-T Manchester on the EXACT bm submission NETLIST.
# Uses the pre-built bm-netlist emit vvp (/tmp/f3_usb.vvp = sigrok_ext_emit_bm_tb.v +
# runs/wokwi/final/nl + flop-init cells + SRAM behav). Pure SET-delay firmwares -> the
# time base governs the edges, so 3-phase fetch must not change them.
ulimit -s 65520 2>/dev/null || true
# NOTE: run this in the FOREGROUND of an interactive shell. The 31 MB bm-netlist vvp needs the
# full 64 MB main-thread stack; some launch contexts (detached/background) cap the main thread at
# 8 MB regardless of `ulimit`, and vvp then segfaults (exit 139) at startup before any sim runs.
set -u
ROOT=/Users/barsat/PE-Chip; cd "$ROOT"
export PATH="$ROOT/_opam/bin:/opt/homebrew/bin:$PATH"; source "$ROOT/local-flow/env.sh" >/dev/null 2>&1
DUMP=/tmp/sigrok_ext_dump.vcd; V=/tmp/f3_usb.vvp
PREP="$ROOT/test/sigrok_ext/vcd_prep.py"; SIGROK=/opt/homebrew/bin/sigrok-cli
W=/tmp/svm; mkdir -p "$W"
# NO subshell: a forked `( ... )` does not get the raised main-thread stack on this macOS host,
# so vvp segfaults on the large netlist. cd in place (ulimit above is in effect for direct exec).
emit(){ cd /tmp; vvp "$V" +PROG="$1" +NWORDS="$2" +RUNCYC="$3" >/dev/null 2>&1; local rc=$?; cd "$ROOT"; return $rc; }

echo "======== SERVO PWM (pure-emit, SET-delay) on bm netlist ========"
python3 -I test/servo_emit/gen_servo.py test/servo_emit >/dev/null 2>&1
for sn in 1p00ms 1p25ms 1p50ms 1p75ms 2p00ms; do
  emit "$ROOT/test/servo_emit/servo_$sn.hex" 4 4000; rc=$?
  if [ $rc -ne 0 ]; then echo "  servo $sn: VVP EXIT $rc"; continue; fi
  # measure high-pulse width directly from LINE0, then sigrok pwm duty (tiled 20ms frame)
  wns=$(python3 -I -c "
import re
code=None;scale=1.0;t=0;tr=[]
for ln in open('$DUMP'):
  ln=ln.strip()
  if ln.startswith('\$timescale'):
    for tok in ln.split():
      if tok.endswith('ps'): scale=0.001
  if ln.startswith('\$var') and ' LINE0 ' in ln: code=ln.split()[3]
  elif ln.startswith('#'): t=int(ln[1:])
  elif code and len(ln)==2 and ln[1]==code and ln[0] in '01': tr.append((t*scale,ln[0]))
hi=[(tr[i][0],tr[i+1][0]) for i in range(len(tr)-1) if tr[i][1]=='1']
print('%.0f'%(hi[0][1]-hi[0][0]) if hi else 'NONE')
")
  python3 -I "$PREP" "$DUMP" "$W/sv.vcd" --chan LINE0=PWM --lead 2000 --trail 4000 --tile PWM=40000:3 >/dev/null 2>&1
  duty=$($SIGROK -i "$W/sv.vcd" -I vcd -P pwm:data=PWM 2>/dev/null|grep -oiE "[0-9.]+%"|head -1)
  echo "  servo $sn: high-pulse=${wns}ns  sigrok-duty=${duty:-NONE}"
done

echo "======== 10BASE-T Manchester (pure SET-delay, T=100) on bm netlist ========"
# half-bit rescaled 20->100 so the 3-phase fetch keeps the dense double-edge queue fed.
# preamble 0x55 + SFD 0xD5 fixed; iterate the payload byte only, so no multi-token
# word-splitting is needed (works whether this is run under bash or sourced into zsh).
for b in A3 00 FF 3C; do
  MANCH_T=100 python3 -I "$ROOT/test/manchester_ind/gen_manch.py" "$ROOT/test/manchester_ind" 55 D5 $b >/dev/null 2>&1
  sync; sleep 0.5   # $readmemh must see the fully-written hex (write-then-read flush)
  NW=$(grep -c . "$ROOT/test/manchester_ind/manch.hex")
  emit "$ROOT/test/manchester_ind/manch.hex" "$NW" 22000; rc=$?
  if [ $rc -ne 0 ]; then echo "  manch [55 D5 $b]: VVP EXIT $rc"; continue; fi
  if python3 -I "$ROOT/test/manchester_ind/decode_manch.py" "$DUMP" 55 D5 $b >/dev/null 2>&1; then
    echo "  manch [55 D5 $b]: PASS (from-spec IEEE decode)"
  else
    got=$(python3 -I "$ROOT/test/manchester_ind/decode_manch.py" "$DUMP" 55 D5 $b 2>&1 | tail -1)
    echo "  manch [55 D5 $b]: FAIL ($got)"
  fi
done
echo "DONE"
