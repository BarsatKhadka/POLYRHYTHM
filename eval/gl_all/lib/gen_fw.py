#!/usr/bin/env python3
"""gen_fw.py -- emit one firmware program (.hex, $readmemh-able) per protocol for the
eval/gl_all SDF gate-level flow, plus a manifest the driver reads.

Each program is built from the ONE PE-Chip ISA (lib/isa/isa.ml), the same verbs the
emulator and RTL decode. Word layout: [31:28]op [27:24]pin [23:16]flags [15:0]operand.
SET drives pin<-value after `delay` ticks (1 tick = 20 ns = 1 clk @ 50 MHz). A trailing
SETC/BRNZ spin parks the sequencer so the waveform is emitted once (pc wraps at 64).

Protocols are REPRESENTATIVE output firmwares (breadth set: UART, SPI, I2C, WS2812,
servo, 1-Wire, IR). Slow real-world protocols (servo/1-Wire/IR) use SCALED ticks so the
GL VCD stays short; this is labelled in the manifest and README. The edge-placement
error G6 measures is the registered-output clk->pad path, identical for every protocol;
what differs per protocol is the timing TOLERANCE (and thus the margin).

Usage: gen_fw.py <outdir>
Writes <outdir>/prog_<name>.hex and <outdir>/manifest.tsv
"""
import sys, os

# ---- ISA encoders ---------------------------------------------------------
def SET(pin, val, delay):            # val: 0=Low 1=High 2=HiZ
    return (1 << 28) | ((pin & 0xF) << 24) | ((val & 0x3) << 16) | (delay & 0xFFFF)
def LOAD(imm):
    return imm & 0xFFFF
def SETM(mask, mode=0):              # kind=Output(flags[5:4]=0); mode=Drive(0)/Release(2); values from accumulator
    return (7 << 28) | ((mode & 0x3) << 16) | (mask & 0xFFFF)
def SETC(c, n):                      # ctr_sel = flags bit2 -> abs bit 18
    return (3 << 28) | ((1 if c == 1 else 0) << 18) | (n & 0xFFFF)
def BRNZ(c, target):
    return (4 << 28) | ((1 if c == 1 else 0) << 18) | (target & 0x1FF)

def spin(prog):
    """append a park spin loop at the current end; returns nothing (mutates prog)."""
    s = len(prog)
    prog.append(SETC(0, 1))
    prog.append(BRNZ(0, s))

# ---- protocol firmwares (lists of 32-bit words) --------------------------
def uart(byte=0x53, pin=0, bit=40):
    """8N1, LSB-first. idle High, start Low, 8 data, stop High. bit=40 ticks=800 ns."""
    p = [SET(pin, 1, bit)]                    # idle high
    p.append(SET(pin, 0, bit))                # start bit
    for k in range(8):
        p.append(SET(pin, (byte >> k) & 1, bit))
    p.append(SET(pin, 1, bit))                # stop high
    spin(p)
    return p

def spi(byte=0xA5, sck=0, mosi=1, half=10):
    """mode-0, MSB-first, 8 bits. SCK period = 2*half = 20 ticks = 400 ns."""
    p = [SET(sck, 0, half), SET(mosi, 0, 0)]  # idle sck low, mosi low (coincident)
    for i in range(8):
        bit = (byte >> (7 - i)) & 1
        p.append(SET(mosi, bit, half))        # data valid
        p.append(SET(sck, 1, 0))              # rising edge (coincident with data cursor)
        p.append(SET(sck, 0, half))           # falling edge
    spin(p)
    return p

def i2c(byte=0x53, scl=0, sda=1, half=10):
    """100 kHz-class write: START, 8 address bits, (no ack driven). SCL period=2*half."""
    p = [SET(scl, 1, half), SET(sda, 1, 0)]   # idle both high
    p.append(SET(sda, 0, half))               # START: SDA high->low while SCL high
    p.append(SET(scl, 0, half))               # SCL low
    for i in range(8):
        bit = (byte >> (7 - i)) & 1
        p.append(SET(sda, bit, half))         # data while SCL low
        p.append(SET(scl, 1, half))           # SCL high (data valid)
        p.append(SET(scl, 0, half))           # SCL low
    p.append(SET(sda, 1, half))               # release SDA
    spin(p)
    return p

def ws2812(bits=(1, 0, 1, 1, 0, 0, 1, 0), pin=0, period=12):
    """pulse-width code: '1' = high 8/low 4, '0' = high 4/low 12-? ; fixed period."""
    p = []
    for b in bits:
        hi = 8 if b else 4
        lo = period - hi
        p.append(SET(pin, 1, lo))             # rising edge after previous low
        p.append(SET(pin, 0, hi))             # falling edge after hi ticks high
    spin(p)
    return p

def servo(pin=0, pulse=75, idle=200):
    """1.5 ms-ish PWM pulse then idle (SCALED ticks)."""
    p = [SET(pin, 1, 10), SET(pin, 0, pulse), SET(pin, 1, idle), SET(pin, 0, 10)]
    spin(p)
    return p

def onewire(pin=0):
    """reset (long low) + presence gap + a write-1 and write-0 time slot (SCALED ticks)."""
    p = [SET(pin, 1, 8),      # idle high
         SET(pin, 0, 48),     # reset pulse (long low)
         SET(pin, 1, 16),     # release -> presence window
         SET(pin, 0, 2),      # write-1: short low
         SET(pin, 1, 10),     # release high (bit=1)
         SET(pin, 0, 10),     # write-0: long low
         SET(pin, 1, 8)]      # release
    spin(p)
    return p

def ir_nec(pin=0, byte=0x53):
    """NEC envelope (mark/space, carrier not modelled): leader + a few bits (SCALED ticks)."""
    p = [SET(pin, 1, 4),
         SET(pin, 0, 90),     # 9 ms leader mark (scaled)
         SET(pin, 1, 45)]     # 4.5 ms space (scaled)
    for i in range(4):                         # 4 representative bits
        bit = (byte >> i) & 1
        p.append(SET(pin, 0, 6))               # 560 us mark (scaled)
        p.append(SET(pin, 1, 17 if bit else 6))# space: long=1, short=0 (scaled)
    p.append(SET(pin, 0, 6))                   # final burst
    p.append(SET(pin, 1, 10))
    spin(p)
    return p

# name -> (program, active_pins, bit_ns, tol_ns, runticks, scaled, note)
PROTOCOLS = [
    ("uart",   uart(),    [0],    800.0,  400.0, 700,  False,
     "8N1 0x53, 40 tick/bit; tol = half-bit sampling window"),
    ("spi",    spi(),     [0, 1], 400.0,  200.0, 500,  False,
     "mode-0 0xA5, SCK 20 tick; tol = half SCK (setup/hold)"),
    ("i2c",    i2c(),     [0, 1], 400.0,  250.0, 700,  False,
     "100k-class write 0x53; tol = tSU;DAT 250 ns @100 kHz"),
    ("ws2812", ws2812(),  [0],    240.0,  150.0, 400,  False,
     "pulse-width 8 bits, 12 tick period; tol = +/-150 ns"),
    ("servo",  servo(),   [0],  5200.0, 1000.0, 600,  True,
     "PWM pulse (SCALED); tol ~1 us positioning"),
    ("onewire",onewire(), [0],  1000.0, 100.0,  400,  True,
     "reset+presence+bit slots (SCALED); tol ~5 us real -> scaled"),
    ("ir",     ir_nec(),  [0],  1120.0, 200.0,  900,  True,
     "NEC envelope (SCALED, no 38 kHz carrier); tol +/-tens us"),
]

# ---- B5: coordinated multi-pin edge (pins 0 and 1 nominally simultaneous) --------
# skew_ticks = the per-pin pad delay (ticks) the calibration pre-compensates for pin1.
def b5_uncal():
    """atomic SETM: pins 0,1 rise on the SAME clock (A2 guarantee). Pad delay then
    re-introduces skew the atomic write cannot fix -- the 'bug exists' baseline."""
    p = [LOAD(0x0003), SETM(0x0003)]           # atomic rising edge on pins 0+1 (reset-low)
    spin(p)
    return p

def b5_cal(skew_ticks=6):
    """per-pin calibrated: schedule pin1 skew_ticks EARLIER (the firmware-scheduled
    equivalent of skew_offset[pin1] = -skew_ticks), so after its pad delay pin1 arrives
    aligned with pin0. This is the doc's split-group tradeoff (loses SETM atomicity,
    gains per-pin alignment)."""
    # delta is the gap AFTER an edge, so pin1's delta sets the pin1->pin0 spacing:
    # pin1 fires first, pin0 fires skew_ticks later. After pin1's pad delay they align.
    p = [SET(1, 1, skew_ticks),                 # pin1 rises first (pre-compensated)
         SET(0, 1, 4)]                           # pin0 rises skew_ticks later
    spin(p)
    return p

def main():
    outdir = sys.argv[1] if len(sys.argv) > 1 else "fw"
    os.makedirs(outdir, exist_ok=True)
    for nm, prog in [("b5_uncal", b5_uncal()), ("b5_cal", b5_cal())]:
        with open(os.path.join(outdir, "prog_%s.hex" % nm), "w") as f:
            for w in prog:
                f.write("%08x\n" % (w & 0xFFFFFFFF))
        print("  wrote %s/prog_%s.hex (%d words)" % (outdir, nm, len(prog)))
    man = open(os.path.join(outdir, "manifest.tsv"), "w")
    man.write("name\tpins\tbit_ns\ttol_ns\trrunticks\tscaled\twords\tnote\n")
    for name, prog, pins, bit_ns, tol_ns, runticks, scaled, note in PROTOCOLS:
        if len(prog) > 64:
            sys.stderr.write("WARN %s: %d words > 64 (prog_mem depth)\n" % (name, len(prog)))
        path = os.path.join(outdir, "prog_%s.hex" % name)
        with open(path, "w") as f:
            for w in prog:
                f.write("%08x\n" % (w & 0xFFFFFFFF))
        man.write("%s\t%s\t%.1f\t%.1f\t%d\t%d\t%d\t%s\n" % (
            name, ",".join(str(p) for p in pins), bit_ns, tol_ns,
            runticks, 1 if scaled else 0, len(prog), note))
        print("  wrote %s (%d words, pins=%s)" % (path, len(prog), pins))
    man.close()
    print("manifest -> %s/manifest.tsv" % outdir)

if __name__ == "__main__":
    main()
