# SPDX-FileCopyrightText: © 2024 Tiny Tapeout
# SPDX-License-Identifier: Apache-2.0
#
# End-to-end test of the PE-Chip SoC -- zero-jitter 4-thread head-sort transceiver
# tt_um_barsat_pe_chip_mt_hs_rx (works for RTL and gate-level sim; the emit/zero-jitter
# path is byte-identical to the mt_hs base -- this test exercises exactly that path):
#   1. load a UART-0x55 appointment program into THREAD 0's program memory (the
#      first 32-word SPI load slot; threads 1-3 zero-filled) over the SPI host
#      port (ui_in[0]=sck, [1]=mosi, [2]=cs_n, [3]=run). Thread 0 owns pin mask
#      0x0001 == pin0 == uo_out[0].
#   2. switch to run mode,
#   3. act as an INDEPENDENT UART receiver on uo_out[0] -- self-synchronise to
#      the start bit, sample 8 data bits at the bit centres, and check 0x55.
# The receiver here is deliberately written from the UART spec, not shared with
# the generator, so it is a real cross-check (STANDARD.md §6 differential idea).

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge

# UART appointment program. Word 0 is `LOAD <byte>`; the rest shifts whatever was
# loaded, so changing only word 0 re-targets the SAME chip to a different byte --
# reprogrammability on unchanged hardware (STANDARD.md §1/§4).
def uart_prog(byte):
    return [0x00000000 | (byte & 0xFF), 0x30000007, 0x100001B2,
            0x200001B2, 0x40000003, 0x100101B2]

MEM_WORDS = 352         # bm load map: thread 0 SRAM (256) + threads 1-3 flops (3 x 32).
                        # Fill ALL of it so every per-thread program memory is zero-defined
                        # -- in gate-level sim an unwritten flop word reads X, and an X on any
                        # sibling thread's pin would poison the whole uo_out bus.
BIT = 434               # UART bit period in clock cycles (operand 0x1B2 = 434)


def ui(sck=0, mosi=0, cs_n=1, run=0):
    return (sck & 1) | ((mosi & 1) << 1) | ((cs_n & 1) << 2) | ((run & 1) << 3)


async def spi_word(dut, word):
    # MSB-first, matching the SoC's shift-left loader.
    for bi in range(31, -1, -1):
        b = (word >> bi) & 1
        dut.ui_in.value = ui(sck=0, mosi=b, cs_n=0)
        await ClockCycles(dut.clk, 2)
        dut.ui_in.value = ui(sck=1, mosi=b, cs_n=0)   # rising edge clocks the bit
        await ClockCycles(dut.clk, 3)
        dut.ui_in.value = ui(sck=0, mosi=b, cs_n=0)
        await ClockCycles(dut.clk, 3)


_clock_started = False


async def load_run_decode(dut, byte):
    dut._log.info("Start PE-Chip load->run->decode test")
    global _clock_started
    if not _clock_started:                 # one clock for the whole sim (tests share it)
        cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())  # 50 MHz
        _clock_started = True

    # Reset, idle in load mode (run=0), cs high.
    dut.ena.value = 1
    dut.uio_in.value = 0
    dut.ui_in.value = ui(cs_n=1)
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 4)

    # Load the program (padded with zeros to fill memory) over SPI.
    dut._log.info(f"Loading UART-0x{byte:02X} program over SPI host port")
    prog = uart_prog(byte)
    words = prog + [0] * (MEM_WORDS - len(prog))
    dut.ui_in.value = ui(cs_n=0)           # select
    for w in words:
        await spi_word(dut, w)
    dut.ui_in.value = ui(cs_n=1)           # deselect
    await ClockCycles(dut.clk, 4)

    # Run.
    dut._log.info("Switching to run mode")
    dut.ui_in.value = ui(run=1)

    # --- independent UART receiver on uo_out[0] ---
    # Read ONLY thread 0's pin (uo_out[0]); never int()-convert the whole bus, so an
    # X on a sibling thread's lane in gate-level sim cannot poison this decode.
    def tx():
        return 1 if str(dut.uo_out.value)[-1] == "1" else 0

    # wait for the idle-high line to establish
    for _ in range(20000):
        await ClockCycles(dut.clk, 1)
        if tx() == 1:
            break
    else:
        assert False, "UART line never went idle-high"

    # wait for the start bit (falling edge to 0)
    for _ in range(20000):
        await ClockCycles(dut.clk, 1)
        if tx() == 0:
            break
    else:
        assert False, "no UART start bit seen"

    # sample 8 data bits at their centres (LSB first)
    await ClockCycles(dut.clk, BIT + BIT // 2)   # move to centre of data bit 0
    rx = 0
    for k in range(8):
        rx |= tx() << k
        await ClockCycles(dut.clk, BIT)

    dut._log.info(f"received byte = 0x{rx:02X} (expected 0x{byte:02X})")
    assert rx == byte, f"expected 0x{byte:02X}, got 0x{rx:02X}"


@cocotb.test()
async def test_uart_load_run(dut):
    """Load UART firmware over SPI, run, and decode with an independent receiver.
    (Reprogrammability -- same chip, different firmware byte -- is shown at the
    chip level by rtl/pe_soc_reprog_tb.v, which iverilog runs cleanly across two
    load/run cycles; cocotb+iverilog does not support multiple tests in one sim.)"""
    await load_run_decode(dut, 0x55)
