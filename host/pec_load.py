#!/usr/bin/env python3
"""pec_load.py -- H2: the PC-side `pec` loader.

One command from a certified `pec build` image to a running chip in simulation:
reads an `image.hex` (the 32-bit-word-per-line format `pec build` emits), then
loads it over SPI and runs it against the Verilated PE-Chip through the SAME
pin-level bridge the H1 host driver uses (`pe_host.PinBridge` / `PeHost`). The
loader is DUT-agnostic: swap the bridge for a demo-board back-end and the same
image loads onto real silicon.

Usage:
    python3 host/pec_load.py <image.hex> [options]

Options:
    --exe PATH        Verilated pin-bridge executable
                      (default: host/obj_dir/pe_bridge; build with host/run_host.sh)
    --ticks N         clocks to run after `run` (default 64)
    --uio BYTE        static byte to drive on uio_in (the external input line)
    --rx N            read back N words from the RX FIFO (A4 parallel port)
    --observe         print the driven output byte uo_out (default if no --rx)
    --expect-out HEX  assert uo_out == HEX after the run (exit nonzero on mismatch)
    --expect-rx W,... assert the RX read-back equals this comma-separated word list

Exit status is 0 on success / assertions met, nonzero otherwise -- so this is a
CI-style `image -> running chip` check.

SPDX-License-Identifier: Apache-2.0
"""
import argparse
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from pe_host import PinBridge, PeHost  # noqa: E402


def read_image(path):
    """Parse a `pec build` hex image: one 32-bit word per line, '#' comments."""
    words = []
    with open(path) as f:
        for lineno, raw in enumerate(f, 1):
            line = raw.split("#", 1)[0].strip()
            if not line:
                continue
            try:
                words.append(int(line, 16) & 0xFFFFFFFF)
            except ValueError:
                sys.exit(f"pec_load: {path}:{lineno}: bad hex word {line!r}")
    if not words:
        sys.exit(f"pec_load: {path}: no instruction words found")
    return words


def parse_int(s):
    return int(s, 0)


def main():
    ap = argparse.ArgumentParser(description="load + run a pec image on the Verilated PE-Chip")
    ap.add_argument("image")
    ap.add_argument("--exe", default=os.path.join(HERE, "obj_dir", "pe_bridge"))
    ap.add_argument("--ticks", type=int, default=64)
    ap.add_argument("--uio", type=parse_int, default=None)
    ap.add_argument("--rx", type=int, default=0)
    ap.add_argument("--observe", action="store_true")
    ap.add_argument("--expect-out", type=parse_int, default=None)
    ap.add_argument("--expect-rx", default=None)
    args = ap.parse_args()

    if not os.path.exists(args.exe):
        sys.exit(f"pec_load: bridge {args.exe} not found -- build it with "
                 f"`source local-flow/env.sh; bash host/run_host.sh` first")

    words = read_image(args.image)
    print(f"pec_load: {args.image}: {len(words)} words -> {args.exe}")

    bridge = PinBridge(args.exe)
    host = PeHost(bridge)
    errors = []
    try:
        host.reset()
        host.select()
        host.load_firmware(words)
        host.deselect()
        if args.uio is not None:
            bridge.set_uio_byte(args.uio)
        host.run()
        host.run_ticks(args.ticks)

        if args.rx:
            got = host.read_rx(args.rx)
            print(f"  RX read-back = {[hex(v) for v in got]}")
            if args.expect_rx is not None:
                exp = [parse_int(x) for x in args.expect_rx.split(",")]
                if got != exp:
                    errors.append(f"RX mismatch: {got} != {exp}")

        if args.observe or not args.rx or args.expect_out is not None:
            out = host.observe_output()
            print(f"  uo_out = {hex(out)}")
            if args.expect_out is not None and out != args.expect_out:
                errors.append(f"uo_out mismatch: {hex(out)} != {hex(args.expect_out)}")
    finally:
        bridge.close()

    if errors:
        print("pec_load: FAIL")
        for e in errors:
            print("   -", e)
        return 1
    print("pec_load: PASS -- image loaded and ran on the Verilated chip")
    return 0


if __name__ == "__main__":
    sys.exit(main())
