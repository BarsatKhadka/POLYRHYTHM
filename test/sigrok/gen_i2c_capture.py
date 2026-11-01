#!/usr/bin/env python3
"""gen_i2c_capture.py -- E12: emit an I2C (SDA/SCL) capture VCD for the sigrok
i2c protocol decoder.

gen_captures.ml emits UART/SPI/WS2812/servo VCDs but no I2C, because the shipped
firmware has no fixed SDA/SCL pin mapping (I2C rides generic pins via the DSL).
sigrok DOES ship an `i2c` decoder, so to give it input we synthesise a
datasheet-correct I2C frame here -- an independent, self-contained waveform (it
is NOT produced by the emulator; it is a reference stimulus whose expected bytes
are encoded in the filename, exactly like gen_captures' naming convention).

Frame: START, address byte 0x48 (7-bit) + write (R/W=0)  ==> bus byte 0x90,
master releases SDA, slave drives ACK (SDA low) during the 9th clock, STOP.
MSB-first, SDA changes while SCL low and is sampled while SCL high -- the I2C
rule the sigrok decoder expects. The capture is emitted already idle-framed
(leading + trailing idle-high) so no separate framing pass is needed.

Usage:  python3 -I test/sigrok/gen_i2c_capture.py <out.vcd>
        (default out: docs/captures/i2c_0x48.vcd)

The expected address 0x48 is in the filename so the oracle byte can never drift.
"""
import sys
import os

# --- timing (ns); one "phase" per SCL half-period --------------------------
PH = 10          # half SCL period
IDLE = 40        # leading/trailing idle so an edge decoder can frame

ADDR7 = 0x48     # 7-bit address (from filename)
RW = 0           # write
BUS_BYTE = (ADDR7 << 1) | RW   # 0x90 -- what travels MSB-first on SDA


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else "docs/captures/i2c_0x48.vcd"
    os.makedirs(os.path.dirname(out) or ".", exist_ok=True)

    # (time, scl, sda) samples; we emit changes only.
    t = 0
    events = []          # list of (time, 'SCL'|'SDA', level)
    scl = 1
    sda = 1

    def put(sig, lvl):
        events.append((t, sig, lvl))

    # idle bus: both high
    put('SCL', 1)
    put('SDA', 1)
    t += IDLE

    # START: SDA 1->0 while SCL high
    sda = 0
    put('SDA', 0)
    t += PH
    # SCL 1->0 to begin first bit
    scl = 0
    put('SCL', 0)
    t += PH

    def clock_bit(bit):
        nonlocal t, scl, sda
        # set SDA while SCL low
        if sda != bit:
            sda = bit
            put('SDA', bit)
        t += PH
        # SCL high (sample window)
        scl = 1
        put('SCL', 1)
        t += PH
        # SCL low (end of bit)
        scl = 0
        put('SCL', 0)
        t += PH

    # 8 data bits, MSB first
    for i in range(8):
        clock_bit((BUS_BYTE >> (7 - i)) & 1)

    # 9th clock = ACK: slave pulls SDA low
    clock_bit(0)

    # STOP: with SCL low, bring SDA low, raise SCL, then SDA 0->1 while SCL high
    if sda != 0:
        sda = 0
        put('SDA', 0)
    t += PH
    scl = 1
    put('SCL', 1)
    t += PH
    sda = 1
    put('SDA', 1)     # STOP
    t += IDLE
    put('SCL', 1)     # trailing idle marker

    # --- write VCD -----------------------------------------------------------
    sym = {'SCL': '!', 'SDA': '"'}
    with open(out, 'w') as f:
        f.write("$timescale 1ns $end\n")
        f.write("$scope module i2c $end\n")
        f.write('$var wire 1 ! SCL $end\n')
        f.write('$var wire 1 " SDA $end\n')
        f.write("$upscope $end\n")
        f.write("$enddefinitions $end\n")
        # group by time, emit in order
        last_t = None
        for (et, sig, lvl) in events:
            if et != last_t:
                f.write("#%d\n" % et)
                last_t = et
            f.write("%d%s\n" % (lvl, sym[sig]))
    n_edges = len(events)
    print("  wrote %s (%d edges, bus byte 0x%02X, addr 0x%02X write+ACK+STOP)"
          % (out, n_edges, BUS_BYTE, ADDR7))


if __name__ == "__main__":
    main()
