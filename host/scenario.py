#!/usr/bin/env python3
"""scenario.py -- end-to-end H1 host scenario against the Verilated PE-Chip.

Proves the full host loop over the chip pins:
    reset -> select -> load firmware A -> run -> read RX FIFO -> assert
          -> reload firmware B after deselect -> run -> observe pins -> assert

Firmware A (telemetry / RX read-back path): releases the uio input byte to
HiZ (so the host drives it like a real external line), then takes three SAMPLE
appointments of different masks over a statically-held input byte 0xA5. The
captured words are read back through the A4 parallel port and checked.

Firmware B (output-drive path, different behaviour): four SET appointments drive
the protocol output byte uo_out to 0x3C, observed directly on the pins -- a
clearly different behaviour, proving reprogram-after-deselect.

Instruction encodings are the SETM-family ops used in rtl/pe_soc_a3_tb.v and the
SET/SETC/BRNZ ops used in rtl/pe_soc_wrap_tb.v.

SPDX-License-Identifier: Apache-2.0
"""
import sys
from pe_host import PinBridge, PeHost


# ---- instruction encoders (match the RTL testbenches) ----
def SET(pin, high, delay):            # op1: drive one pin, inter-event delay
    val = 1 if high else 0
    return (0x1 << 28) | (pin << 24) | (val << 16) | (delay & 0xFFFF)

def SETM_HIZ(mask):                   # op7 kind=00 mode=10: release masked pins
    return 0x70020000 | (mask & 0xFFFF)

def SAMPLE(mask):                     # op7 kind=01: capture pin_in & mask -> RX
    return 0x70100000 | (mask & 0xFFFF)

def LOAD(n):                          # op0: stage the next appointment's delay
    return n & 0xFFFF

def SETC(val):                        # op3: load counter c0
    return 0x30000000 | (val & 0xFF)

def BRNZ(target):                     # op4: branch to target while c0 != 0
    return 0x40000000 | (target & 0x1FF)


HELD_BYTE = 0xA5                      # static value the host drives on uio_in

# A: three samples of the held byte through three masks.
#    key 20: mask 0xFF00 -> 0xA500 ; key 40: mask 0x0F00 -> 0x0500 ;
#    key 60: mask 0xF000 -> 0xA000.  Then spin so pc parks.
FW_A = [
    SETM_HIZ(0xFF00),   # [0] release uio byte (chip stops driving it)
    LOAD(20),           # [1]
    SAMPLE(0xFF00),     # [2]  -> rx[0] = 0xA500
    LOAD(20),           # [3]
    SAMPLE(0x0F00),     # [4]  -> rx[1] = 0x0500
    LOAD(20),           # [5]
    SAMPLE(0xF000),     # [6]  -> rx[2] = 0xA000
    SETC(1),            # [7] spin top
    BRNZ(7),            # [8] loop forever
]
EXPECT_A = [0xA500, 0x0500, 0xA000]

# B: drive uo_out to 0x3C (pins 2,3,4,5 high), then spin.
FW_B = [
    SET(2, True, 4),    # [0] key 0
    SET(3, True, 4),    # [1] key 4
    SET(4, True, 4),    # [2] key 8
    SET(5, True, 4),    # [3] key 12
    SETC(1),            # [4] spin top
    BRNZ(4),            # [5] loop forever
]
EXPECT_B = 0x3C


def main():
    exe = sys.argv[1] if len(sys.argv) > 1 else "host/obj_dir/pe_bridge"
    bridge = PinBridge(exe)
    host = PeHost(bridge)
    errors = []

    try:
        # ---------- Firmware A: load -> run -> verify checksum -> read RX ----------
        host.reset()
        host.select()
        host.load_firmware(FW_A)
        host.deselect()
        bridge.set_uio_byte(HELD_BYTE)     # host drives the external input line
        host.run()

        # H1: verify the loaded program by checksum read-back BEFORE trusting it.
        exp_csum_a = host.program_checksum(FW_A)
        got_csum_a = host.read_checksum()
        print(f"  [A] checksum read-back = {hex(got_csum_a)} (expected {hex(exp_csum_a)})")
        if got_csum_a != exp_csum_a:
            errors.append(f"firmware A checksum mismatch: {hex(got_csum_a)} != {hex(exp_csum_a)}")

        host.run_ticks(300)                # run past the last sample (key 60)
        got_a = host.read_rx_serial(len(EXPECT_A))   # A4 serial read-back of the RX FIFO
        print(f"  [A] serial RX read-back = {[hex(v) for v in got_a]} "
              f"(expected {[hex(v) for v in EXPECT_A]})")
        if got_a != EXPECT_A:
            errors.append(f"firmware A serial RX mismatch: {got_a} != {EXPECT_A}")

        # ---------- Firmware B: reload after deselect -> verify checksum -> observe ----------
        host.reload(FW_B)
        exp_csum_b = host.program_checksum(FW_B)
        got_csum_b = host.read_checksum()
        print(f"  [B] checksum read-back = {hex(got_csum_b)} (expected {hex(exp_csum_b)})")
        if got_csum_b != exp_csum_b:
            errors.append(f"firmware B checksum mismatch: {hex(got_csum_b)} != {hex(exp_csum_b)}")

        host.run_ticks(60)                 # run past the last SET (key 12)
        got_b = host.observe_output()
        print(f"  [B] uo_out = {hex(got_b)} (expected {hex(EXPECT_B)})")
        if got_b != EXPECT_B:
            errors.append(f"firmware B output mismatch: {hex(got_b)} != {hex(EXPECT_B)}")

    finally:
        bridge.close()

    if errors:
        print("FAIL")
        for e in errors:
            print("   -", e)
        return 1
    print("PASS: load -> run -> verify-by-checksum -> serial RX read-back -> "
          "reload-after-deselect -> verify-by-checksum -> observe")
    return 0


if __name__ == "__main__":
    sys.exit(main())
