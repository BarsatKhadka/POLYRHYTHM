#!/usr/bin/env python3
"""decode_dshot16.py -- INDEPENDENT from-spec DShot-16 decoder.

Reads the chip's emitted line (VCD channel LINE0 = uo_out[0]), measures each bit's high
pulse width, and decodes the 16-bit DShot frame PURELY from the published DShot spec --
it does NOT import the emitter or our oracle. It auto-thresholds long-vs-short at the
mid-point of the observed pulse widths (a real DShot ESC does the same relative to the
bit period), extracts [throttle:11][telemetry:1][crc:4] MSB-first, recomputes the DShot
CRC from the 12-bit value, and asserts it matches the transmitted 4 CRC bits.

Usage: decode_dshot16.py <dump.vcd> <expected_throttle> <expected_telem>
"""
import sys

def parse_vcd_line0(path):
    code = None; scale = 1.0; transitions = []; t = 0
    for ln in open(path):
        ln = ln.strip()
        if ln.startswith("$timescale"):
            # e.g. "$timescale 1ns $end" or "$timescale 1ps $end"
            toks = ln.split()
            for tok in toks:
                if tok.endswith("ns"): scale = 1.0
                elif tok.endswith("ps"): scale = 0.001
        if ln.startswith("$var") and " LINE0 " in ln:
            code = ln.split()[3]
        elif ln.startswith("#"):
            t = int(ln[1:])
        elif code and len(ln) == 2 and ln[1] == code and ln[0] in "01":
            transitions.append((t * scale, int(ln[0])))
    return transitions

def dshot_crc(v):
    return (v ^ (v >> 4) ^ (v >> 8)) & 0xF

def decode(transitions):
    # collect high pulses as (rise_time, width); DShot bits are a FIXED period, the
    # high/period DUTY ratio encodes the bit (spec: '1' ~75% high, '0' ~37% high), so
    # threshold by duty -- robust to all-ones / all-zeros frames (unlike min/max).
    pulses = []  # (rise, width)
    rise = None
    for (tt, lv) in transitions:
        if lv == 1: rise = tt
        elif lv == 0 and rise is not None:
            pulses.append((rise, tt - rise)); rise = None
    if len(pulses) < 16:
        return None, f"only {len(pulses)} pulses found (<16)"
    p16 = pulses[:16]
    rises = [r for (r, _) in p16]
    # bit period = median rise-to-rise gap (constant by construction)
    gaps = sorted(rises[i+1] - rises[i] for i in range(len(rises)-1))
    period = gaps[len(gaps)//2]
    bits = [1 if (w / period) > 0.5 else 0 for (_, w) in p16]   # MSB-first, duty threshold
    frame = 0
    for b in bits: frame = (frame << 1) | b
    value = frame >> 4
    crc_rx = frame & 0xF
    return (frame, value, crc_rx), None

if __name__ == "__main__":
    vcd = sys.argv[1]; exp_thr = int(sys.argv[2]); exp_tel = int(sys.argv[3])
    tr = parse_vcd_line0(vcd)
    res, err = decode(tr)
    if err:
        print(f"  FAIL: {err}"); sys.exit(1)
    frame, value, crc_rx = res
    crc_calc = dshot_crc(value)
    thr = value >> 1; tel = value & 1
    crc_ok = (crc_rx == crc_calc)
    val_ok = (thr == exp_thr and tel == exp_tel)
    print(f"  decoded frame=0x{frame:04X}  throttle={thr}  telem={tel}  crc_rx=0x{crc_rx:X} crc_calc=0x{crc_calc:X}")
    if crc_ok and val_ok:
        print(f"  PASS  (independent from-spec DShot-16 decode: CRC valid, payload == emitted {exp_thr}/{exp_tel})")
        sys.exit(0)
    else:
        print(f"  FAIL  crc_ok={crc_ok} val_ok={val_ok} (expected throttle={exp_thr} telem={exp_tel})")
        sys.exit(1)
