# SPDX-License-Identifier: Apache-2.0
#
# E11 -- third-party bus-model oracle for SPI (cocotbext-spi).
#
# Second independent decoder for the chip's SPI CONTROLLER role. The chip drives
# a framed mode-0 (CPOL=0, CPHA=0) MSB-first transfer on cs/sclk/mosi; an
# outside-the-team SPI slave model -- cocotbext-spi's SpiSlaveBase (Spencer
# Chang) -- samples MOSI on each SCLK rising edge, delimited by CS, knowing
# nothing about our clock, program or encoding, and recovers the byte. We assert
# it equals the byte the firmware transmitted.
#
#   Oracle #1 (in-repo): the spec-written SPI receiver in test/spi_stress.
#   Oracle #2 (here):    cocotbext-spi SpiSlaveBase, a framed-transfer decoder.
#
# COMPAT NOTE (honest): cocotbext-spi 0.5.0 targets cocotb 1.x and needs two
# cocotb-2.x compatibility shims, both installed BELOW before the package is
# imported/used (we patch cocotb, never the third-party package on disk):
#   1. `cocotb.clock.BaseClock` -- removed in cocotb 2.x (only `Clock` remains);
#      the package does `class _SpiClock(BaseClock)` at import. We alias a minimal
#      base. (We use SpiSlaveBase, which never instantiates _SpiClock, so the
#      alias only has to satisfy the import.)
#   2. `cocotb.types.Logic.integer` -- the package reads `signal.value.integer`;
#      for a 1-bit (scalar) net cocotb 2.x returns a `Logic`, which exposes the
#      value via int(logic) but dropped the `.integer` accessor (LogicArray, for
#      vectors, still has it). We add `.integer` back as int(self).
# Every other cocotb-1.x API the package uses (cocotb.utils.get_sim_steps,
# Timer(units=), LogicArray.integer) still works in cocotb 2.1.0 as a deprecated
# shim, so these two patches are sufficient to run the real decoder.
#
# Flow: reset -> bit-bang an SPI-controller program into on-chip program memory
# over the host loader (ui_in[0]=sck,[1]=mosi,[2]=cs_n,[3]=run) -> run -> the
# chip drives one byte out on uo_out[0..2]; the external slave decodes it.
#
# The DUT is instantiated UNMODIFIED by tb_spi.v; this file loads firmware,
# reads pins, and attaches the third-party decoder.

import os
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles

# ---- BaseClock compatibility shim (see COMPAT NOTE) ----------------------
import cocotb.clock as _ck
if not hasattr(_ck, "BaseClock"):
    class _BaseClockShim:
        def __init__(self, signal):
            self.signal = signal
    _ck.BaseClock = _BaseClockShim

from cocotb.types import Logic as _Logic
if not hasattr(_Logic, "integer"):
    _Logic.integer = property(lambda self: int(self))

from cocotbext.spi import SpiBus, SpiConfig, SpiSlaveBase

# ---- chip / ISA constants ------------------------------------------------
CLK_NS = 20
MEM_WORDS = 64                 # program memory is 64 x 32 (src/prog_mem_flop.v)

CS_PIN, SCK_PIN, MOSI_PIN = 0, 1, 2     # uo_out[0], uo_out[1], uo_out[2]
DATA_BYTE = int(os.environ.get("E11_SPI_BYTE", "0xA5"), 0)

# ISA encode: [31:28]op [27:24]pin [23:16]flags [15:0]operand  (lib/isa/isa.ml)
OP_SET, OP_SETC, OP_BRNZ = 1, 3, 4
V_LOW, V_HIGH = 0, 1

def _enc(op, pin, flags, operand):
    return ((op & 0xF) << 28) | ((pin & 0xF) << 24) | ((flags & 0xFF) << 16) | (operand & 0xFFFF)

def SET(pin, val, delay=0):
    return _enc(OP_SET, pin, val, delay)


def spi_ctrl_prog(byte, d=10):
    """SPI mode-0, MSB-first, one-byte controller transfer on cs=pin0 / sck=pin1
    / mosi=pin2 (docs/spi-test.md).  CS idles high, drops for the frame; MOSI is
    set while SCK is low and the slave samples it on the SCK rising edge; a
    terminal SETC/BRNZ spin parks the PC so exactly one frame is emitted."""
    cs, sck, mosi = CS_PIN, SCK_PIN, MOSI_PIN
    p = []
    p.append(SET(cs, V_HIGH, 50))       # idle: CS high (long lead-in to attach the sink)
    p.append(SET(sck, V_LOW, d))        # clock idle low
    p.append(SET(cs, V_LOW, d))         # frame start (CS falling)
    for k in range(8):                  # MSB first
        bit = (byte >> (7 - k)) & 1
        p.append(SET(mosi, V_HIGH if bit else V_LOW, d))  # data while SCK low
        p.append(SET(sck, V_HIGH, d))   # SCK rising: slave samples MOSI (CPHA=0)
        p.append(SET(sck, V_LOW, d))    # SCK falling
    p.append(SET(cs, V_HIGH, d))        # frame end (CS rising)
    spin = len(p)                        # park the PC: SETC c0,1 ; BRNZ c0 -> SETC
    p.append(_enc(OP_SETC, 0, 0, 1))
    p.append(_enc(OP_BRNZ, 0, 0, spin))
    assert len(p) <= MEM_WORDS, f"SPI program is {len(p)} words, exceeds {MEM_WORDS}"
    return p + [0] * (MEM_WORDS - len(p))


def ui(sck=0, mosi=0, cs_n=1, run=0):
    return (sck & 1) | ((mosi & 1) << 1) | ((cs_n & 1) << 2) | ((run & 1) << 3)


async def spi_word(dut, word):
    for bi in range(31, -1, -1):
        b = (word >> bi) & 1
        dut.ui_in.value = ui(sck=0, mosi=b, cs_n=0)
        await ClockCycles(dut.clk, 2)
        dut.ui_in.value = ui(sck=1, mosi=b, cs_n=0)
        await ClockCycles(dut.clk, 3)
        dut.ui_in.value = ui(sck=0, mosi=b, cs_n=0)
        await ClockCycles(dut.clk, 3)


async def load_and_run(dut, words):
    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())
    dut.ena.value = 1
    dut.uio_in.value = 0
    dut.ui_in.value = ui(cs_n=1)
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 4)

    dut._log.info("Loading SPI-controller program over the SPI host port")
    dut.ui_in.value = ui(cs_n=0)
    for w in words:
        await spi_word(dut, w)
    dut.ui_in.value = ui(cs_n=1)
    await ClockCycles(dut.clk, 4)

    dut._log.info("Switching to run mode")
    dut.ui_in.value = ui(run=1)


class SpiSink(SpiSlaveBase):
    """Minimal independent SPI slave: capture one word's MOSI per CS frame.
    SpiSlaveBase.__init__ reads self._config, so set it before super().__init__."""
    def __init__(self, bus):
        self._config = SpiConfig(
            word_width=8, cpol=False, cpha=False, msb_first=True,
            cs_active_low=True, data_output_idle=1)
        self.content = None
        super().__init__(bus)

    async def _transaction(self, frame_start, frame_end):
        await frame_start
        self.content = int(await self._shift(self._config.word_width, tx_word=None))
        await frame_end


@cocotb.test()
async def test_spi_cocotbext_oracle(dut):
    """Confirm the emitted SPI byte with the external cocotbext-spi slave model.

    The sink is a SECOND, independent decoder (first is the spec-written receiver
    in test/spi_stress). Agreement -- neither sharing code with the on-chip
    generator -- is the E11 cross-check for SPI."""
    words = spi_ctrl_prog(DATA_BYTE)
    await load_and_run(dut, words)

    # Attach the third-party decoder only AFTER the chip is reset, running, and
    # has driven CS to its idle-HIGH lead-in -- so the first CS falling edge the
    # slave sees is the real frame start, not an X->0 power-up transition.
    for _ in range(2000):
        await ClockCycles(dut.clk, 1)
        if str(dut.cs.value) == "1":
            break
    else:
        assert False, "SPI CS never reached idle-high after run"
    sink = SpiSink(SpiBus(dut))     # attaches to dut.sclk/mosi/miso/cs

    for _ in range(600):
        await ClockCycles(dut.clk, 20)
        if sink.content is not None:
            break
    else:
        assert False, "cocotbext-spi SpiSlaveBase decoded no frame on uo_out[0..2]"

    got = sink.content & 0xFF
    dut._log.info(
        f"cocotbext-spi SpiSlaveBase decoded 0x{got:02X} "
        f"(firmware transmitted 0x{DATA_BYTE:02X})")
    assert got == (DATA_BYTE & 0xFF), (
        f"SPI oracle mismatch: cocotbext-spi read 0x{got:02X}, "
        f"expected 0x{DATA_BYTE:02X}")
    dut._log.info("E11 SPI oracle PASS: an independent (cocotbext-spi) decoder "
                  "confirmed the emitted byte")
