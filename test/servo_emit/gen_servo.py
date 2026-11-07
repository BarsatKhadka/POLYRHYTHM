#!/usr/bin/env python3
# Pure-EMIT servo-PWM firmware (no WAITPIN, no loopback) on uo_out[0].
# Unlike test/pulse_loopback{,_rx}/ (which gate the pulse on a WAITPIN of the
# looped-back pin and therefore HANG on an emit-only testbench), this emits the
# servo pulse purely from SCHEDULED SET appointments -- the time base governs the
# edges, so it is identical under the 2-phase and 3-phase fetch (the same reason
# UART/DShot/Manchester emit unchanged on the bm netlist).
#
# SET applies the level at the current time cursor, THEN advances the cursor by
# the delay field (same convention as test/manchester_ind/gen_manch.py and
# test/loopback_rtl). So:
#   SET p0=0 delay=LEAD   -> LOW at t=0,       cursor -> LEAD
#   SET p0=1 delay=W      -> HIGH at t=LEAD,   cursor -> LEAD+W   (rising)
#   SET p0=0 delay=TRAIL  -> LOW at t=LEAD+W,  cursor -> LEAD+W+TRAIL  (falling)
# High-pulse width = W ticks = the servo position (1 ms -> 100 ticks).
import sys, os
PIN = 0
LEAD = 100
TRAIL = 200
def SET(pin, hi, d): return (1 << 28) | (pin << 24) | ((1 if hi else 0) << 16) | (d & 0xFFFF)
# name -> high-pulse width W in ticks (100 ticks == 1 ms, matching pulse_loopback)
POS = {"1p00ms": 100, "1p25ms": 125, "1p50ms": 150, "1p75ms": 175, "2p00ms": 200}
def build(W):
    return [SET(PIN, 0, LEAD), SET(PIN, 1, W), SET(PIN, 0, TRAIL), SET(PIN, 0, TRAIL)]
if __name__ == "__main__":
    outdir = sys.argv[1] if len(sys.argv) > 1 else "test/servo_emit"
    os.makedirs(outdir, exist_ok=True)
    for name, W in POS.items():
        prog = build(W)
        with open(f"{outdir}/servo_{name}.hex", "w") as f:
            for w in prog: f.write("%08x\n" % w)
    print("wrote %d servo emit firmwares (W=%s ticks)" % (len(POS), sorted(POS.values())))
