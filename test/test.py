# SPDX-FileCopyrightText: © 2024 Tiny Tapeout
# SPDX-License-Identifier: Apache-2.0
#
# End-to-end test of the PE-Chip SoC (works for RTL and gate-level sim):
#   1. load a UART-0x55 appointment program into the on-chip program memory
#      over the SPI host port (ui_in[0]=sck, [1]=mosi, [2]=cs_n, [3]=run),
#   2. switch to run mode,
#   3. act as an INDEPENDENT UART receiver on uo_out[0] -- self-synchronise to
#      the start bit, sample 8 data bits at the bit centres, and check 0x55.
# The receiver here is deliberately written from the UART spec, not shared with
# the generator, so it is a real cross-check (STANDARD.md §6 differential idea).

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge

# UART-0x55 appointment program (same words proven in rtl/pe_soc_tb.v).
PROG = [0x00000055, 0x30000007, 0x100001B2, 0x200001B2, 0x40000003, 0x100101B2]
MEM_WORDS = 64          # fill the whole program memory so every GL fetch is defined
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


@cocotb.test()
async def test_uart_load_run(dut):
    dut._log.info("Start PE-Chip load->run->decode test")
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())  # 50 MHz

    # Reset, idle in load mode (run=0), cs high.
    dut.ena.value = 1
    dut.uio_in.value = 0
    dut.ui_in.value = ui(cs_n=1)
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 4)

    # Load the program (padded with zeros to fill memory) over SPI.
    dut._log.info("Loading program over SPI host port")
    words = PROG + [0] * (MEM_WORDS - len(PROG))
    dut.ui_in.value = ui(cs_n=0)           # select
    for w in words:
        await spi_word(dut, w)
    dut.ui_in.value = ui(cs_n=1)           # deselect
    await ClockCycles(dut.clk, 4)

    # Run.
    dut._log.info("Switching to run mode")
    dut.ui_in.value = ui(run=1)

    # --- independent UART receiver on uo_out[0] ---
    def tx():
        return int(dut.uo_out.value) & 1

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
    byte = 0
    for k in range(8):
        byte |= tx() << k
        await ClockCycles(dut.clk, BIT)

    dut._log.info(f"received byte = 0x{byte:02X}")
    assert byte == 0x55, f"expected 0x55, got 0x{byte:02X}"
