#!/usr/bin/env python3
"""gen_dshot16.py -- emit a FULL 16-bit DShot frame (11 throttle + 1 telemetry + 4 CRC)
from the real chip, pulse-width coded, for an INDEPENDENT from-spec decode.

Previously TEMPO only demonstrated a reduced 6/7-bit DShot-class frame (memory-depth
limit of the loopback recognizer). This emits the full 16-bit spec frame (emit-only, 2
instructions/bit = ~34 words, fits the 64-word flop memory), with the standard DShot
CRC host-computed, so a separate-codebase decoder (decode_dshot16.py) can verify the
whole frame INCLUDING the CRC off the chip's own emitted line.

DShot frame (MSB-first): [throttle:11][telemetry:1][crc:4]
  value12 = (throttle<<1) | telemetry ;  crc = (value12 ^ value12>>4 ^ value12>>8) & 0xF
Bit coding: each bit is a high pulse within a fixed period P; long high = 1, short = 0.

ISA word [31:28]op [27:24]pin [23:16]flags [15:0]operand ; SET op=1, High flags=1, Low flags=0.
"""
import sys

P  = 60   # bit period (ticks)
W1 = 45   # high width for a 1 (long)
W0 = 20   # high width for a 0 (short)
PIN = 0   # uo_out[0]

def dshot_crc(value12):
    return (value12 ^ (value12 >> 4) ^ (value12 >> 8)) & 0xF

def frame16(throttle, telem):
    v = ((throttle & 0x7FF) << 1) | (telem & 1)
    return (v << 4) | dshot_crc(v), v

def SET(pin, high, delay):
    return (1 << 28) | (pin << 24) | ((1 if high else 0) << 16) | (delay & 0xFFFF)

def build(throttle, telem):
    fr, _ = frame16(throttle, telem)
    prog = []
    for i in range(15, -1, -1):           # MSB-first
        b = (fr >> i) & 1
        w = W1 if b else W0
        prog.append(SET(PIN, 1, w))        # high for w
        prog.append(SET(PIN, 0, P - w))    # low for the rest of the period
    prog.append(SET(PIN, 0, P))            # trailing idle-low so the last fall is captured
    return prog, fr

if __name__ == "__main__":
    outdir = sys.argv[1] if len(sys.argv) > 1 else "test/dshot16"
    # a few throttle/telemetry payloads
    cases = [(0,0),(1000,0),(2047,1),(1234,0),(0x555,1),(0x2AA,0)]
    man = open(f"{outdir}/manifest.txt", "w")
    for thr, tel in cases:
        prog, fr = build(thr, tel)
        name = f"dshot16_t{thr}_tel{tel}"
        with open(f"{outdir}/{name}.hex", "w") as f:
            for w in prog:
                f.write("%08x\n" % w)
        man.write(f"{name} {len(prog)} {thr} {tel} {fr:04x}\n")
        print(f"  {name}: words={len(prog)} throttle={thr} telem={tel} frame=0x{fr:04X} crc=0x{fr&0xF:X}")
    man.close()
    print("gen_dshot16: wrote full 16-bit DShot frames (host-computed CRC) + manifest")
