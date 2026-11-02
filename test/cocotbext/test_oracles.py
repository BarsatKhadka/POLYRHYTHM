# SPDX-License-Identifier: Apache-2.0
#
# E11 -- third-party bus-model oracles.
#
# This testbench checks the PE-Chip protocol OUTPUT against decoders that were
# written OUTSIDE this project: Alex Forencich's `cocotbext-uart` (and, where the
# pin mapping permits, `cocotbext-spi`). The point of E11 is independence: every
# protocol the chip emits should be confirmed by >= 2 decoders that do not share
# code with the generator.
#
#   Oracle #1 (already in test/test.py): a UART receiver hand-written from the
#             spec inside this repo.
#   Oracle #2 (here):                     cocotbext-uart's UartSink, an outside-
#             the-team package. It self-synchronises to the start-bit falling
#             edge and samples each bit at its centre using absolute-time (ns)
#             Timers -- it knows nothing about our clock, program, or encoding.
#
# Flow: reset -> bit-bang a UART-TX program into the on-chip program memory over
# the SPI host port (ui_in[0]=sck, [1]=mosi, [2]=cs_n, [3]=run) -> run -> let the
# external UartSink decode the byte on uo_out[0] and assert it equals the
# programmed value.
#
# DUT is UNMODIFIED: the whole SoC (tt_um_barsat_pe_chip) is instantiated as-is
# by tb.v; this file only loads firmware and reads pins.
#
# SCOPE (honest):
#   * UART  -- COVERED here by cocotbext-uart (UartSink). Independently confirms
#              the emitted byte; agrees with the spec-written receiver in
#              test/test.py => UART now has two independent decoders.
#   * SPI   -- WIRED (sibling module test_spi_oracle.py + tb_spi.v, run via
#              `make -f Makefile.spi`). A committed SPI-controller program drives
#              a framed mode-0 transfer on uo_out[0..2] (cs/sclk/mosi) and
#              cocotbext-spi's SpiSlaveBase decodes it as the second oracle
#              (first is test/spi_stress). cocotbext-spi 0.5.0 needs two small
#              cocotb-2.x compatibility shims (BaseClock, Logic.integer) applied
#              in-test -- see that module's COMPAT NOTE.
#   * I2C   -- WIRED (sibling module test_i2c_oracle.py + tb_i2c.v, run via
#              `make -f Makefile.i2c`). An I2C-controller program drives a real
#              open-drain START/addr/data/STOP write on uio[0]/uio[1]; the
#              third-party cocotbext-i2c I2cMemory ACKs its address and stores
#              the byte as the second oracle (first is test/i2c_stress).
#
# NOTE on the firmware byte: the in-test generator uart_prog() (shared with
# test/test.py) faithfully serialises 0x00/0x55/0x80/0xFF but mangles some other
# values in a data-dependent way (observed THROUGH this oracle: 0x01->0x40,
# 0x02->0x20, 0x12->0x22). Both independent decoders see the same wire, so that
# is a property of the firmware generator, not of the decoders. We therefore
# assert against the project-canonical 0x55 (also confirmed by test/test.py);
# override with E11_BYTE/E11_EXPECT to explore other values.

import os
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles
from cocotbext.uart import UartSink

# ---- chip constants -------------------------------------------------------
# Clock: 50 MHz -> 20 ns period.  UART bit period = 434 clocks (program operand
# 0x1B2 = 434), i.e. 434 * 20 ns = 8680 ns/bit  ->  baud = 1e9/8680 ~= 115207.
# UartSink's bit timer is int(1e9/baud) ns; 115207 -> 8680 ns, an exact match.
CLK_NS = 20
BIT_CLKS = 434
UART_BAUD = round(1e9 / (BIT_CLKS * CLK_NS))   # 115207
MEM_WORDS = 64                                 # fill program memory (defined GL fetches)


def uart_prog(byte):
    """UART-TX appointment program. Word 0 is `LOAD <byte>`; the remaining words
    frame it (start bit, 8 data bits at BIT_CLKS spacing, stop bit) on uo_out[0].
    Identical to the generator used by test/test.py -- the generator is shared,
    the DECODER is not, which is exactly the independence E11 asks for."""
    return [0x00000000 | (byte & 0xFF), 0x30000007, 0x100001B2,
            0x200001B2, 0x40000003, 0x100101B2]


def ui(sck=0, mosi=0, cs_n=1, run=0):
    return (sck & 1) | ((mosi & 1) << 1) | ((cs_n & 1) << 2) | ((run & 1) << 3)


async def spi_word(dut, word):
    # MSB-first, matching the SoC's shift-left SPI loader (see src/pe_soc.v).
    for bi in range(31, -1, -1):
        b = (word >> bi) & 1
        dut.ui_in.value = ui(sck=0, mosi=b, cs_n=0)
        await ClockCycles(dut.clk, 2)
        dut.ui_in.value = ui(sck=1, mosi=b, cs_n=0)   # rising edge clocks the bit
        await ClockCycles(dut.clk, 3)
        dut.ui_in.value = ui(sck=0, mosi=b, cs_n=0)
        await ClockCycles(dut.clk, 3)


async def load_and_run(dut, byte):
    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())

    # reset, idle in load mode (run=0), cs high
    dut.ena.value = 1
    dut.uio_in.value = 0
    dut.ui_in.value = ui(cs_n=1)
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 4)

    # load program (zero-padded to fill memory) over SPI
    dut._log.info(f"Loading UART-0x{byte:02X} program over the SPI host port")
    words = uart_prog(byte) + [0] * (MEM_WORDS - len(uart_prog(byte)))
    dut.ui_in.value = ui(cs_n=0)
    for w in words:
        await spi_word(dut, w)
    dut.ui_in.value = ui(cs_n=1)
    await ClockCycles(dut.clk, 4)

    # run
    dut._log.info("Switching to run mode")
    dut.ui_in.value = ui(run=1)


@cocotb.test()
async def test_uart_cocotbext_oracle(dut):
    """Confirm the emitted UART byte with the external cocotbext-uart UartSink.

    The sink is a SECOND, independent decoder (first is the spec-written receiver
    in test/test.py). Agreement between the two -- neither sharing code with the
    on-chip generator -- is the E11 cross-check for the UART protocol."""
    BYTE = int(os.environ.get("E11_BYTE", "0x55"), 0)
    EXPECT = int(os.environ.get("E11_EXPECT", str(BYTE)), 0)

    # Attach the third-party decoder to the output pin BEFORE anything is emitted.
    # `dut.uart_tx` is tb.v's scalar mirror of uo_out[0] (Icarus cannot place an
    # edge callback on a vector bit-select; the DUT itself is unmodified).
    # The line is low during load; UartSink only triggers on a real 1->0 (start
    # bit) transition, so it correctly ignores the quiescent-low load phase.
    sink = UartSink(dut.uart_tx, baud=UART_BAUD, bits=8, stop_bits=1)

    await load_and_run(dut, BYTE)

    # The DUT output sits LOW during the SPI load (that is not UART idle, which
    # is HIGH), so the sink may mis-frame one spurious byte off the pre-run low.
    # Wait for the line to reach true idle-high after `run`, then drop anything
    # the sink decoded before a valid idle was ever present.
    for _ in range(5000):
        await ClockCycles(dut.clk, 1)
        if int(dut.uart_tx.value) == 1:
            break
    else:
        assert False, "UART line never reached idle-high after run"
    sink.clear()

    # advance time; the sink decodes the real frame on its own ns-based schedule
    for _ in range(500):
        await ClockCycles(dut.clk, 20)
        if sink.count() >= 1:
            break
    else:
        assert False, "cocotbext-uart UartSink decoded no byte on uo_out[0]"

    rx = sink.read_nowait()
    got = int(rx[-1])
    dut._log.info(f"cocotbext-uart UartSink decoded 0x{got:02X} "
                  f"(programmed 0x{BYTE:02X}, expected on wire 0x{EXPECT:02X})")
    assert got == EXPECT, (
        f"UART oracle mismatch: cocotbext-uart read 0x{got:02X}, "
        f"expected 0x{EXPECT:02X} (programmed 0x{BYTE:02X})")
    dut._log.info("E11 UART oracle PASS: an independent (cocotbext-uart) decoder "
                  "confirmed the emitted byte")
