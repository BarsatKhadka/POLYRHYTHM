# SPDX-License-Identifier: Apache-2.0
#
# E11 -- third-party bus-model oracle for I2C (cocotbext-i2c).
#
# Second independent decoder for the chip's I2C CONTROLLER role. The chip is the
# I2C controller (role_matrix.md: "I2C controller +clock-stretch, ACK/NACK
# branch"); the complementing peer is an outside-the-team I2C *target*:
# cocotbext-i2c's `I2cMemory` (Alex Forencich). It sits on the open-drain SCL/SDA
# bus knowing nothing about our clock, program or encoding, follows START /
# address / data / STOP purely from the bus edges, ACKs its address, and stores
# the byte we write. We then assert its memory holds exactly the byte the
# firmware drove -- an independent confirmation of the emitted I2C transaction.
#
#   Oracle #1 (in-repo): the hand-written two-wire decoder in test/i2c_stress.
#   Oracle #2 (here):    cocotbext-i2c I2cMemory, a reactive bus device.
#
# Flow: reset -> bit-bang an I2C-write program into on-chip program memory over
# the SPI host loader (ui_in[0]=sck,[1]=mosi,[2]=cs_n,[3]=run) -> run -> the chip
# drives a full START/addr(0xA0)/data(0x55)/STOP on uio[0]=SCL, uio[1]=SDA; the
# external I2cMemory decodes it and stores 0x55; we read its memory back.
#
# The open-drain bus (wired-AND + pull-up) is modelled in tb_i2c.v; the DUT is
# instantiated there UNMODIFIED. This file only loads firmware and attaches the
# third-party device.

import os
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles
from cocotbext.i2c import I2cMemory

# ---- chip / ISA constants ------------------------------------------------
CLK_NS = 20
MEM_WORDS = 64                 # program memory is 64 x 32 (src/prog_mem_flop.v)

SCL_PIN = 8                    # uio[0]
SDA_PIN = 9                    # uio[1]

DEV_ADDR = 0x50                # I2cMemory default device address
DATA_BYTE = int(os.environ.get("E11_I2C_BYTE", "0x55"), 0)

# ISA encode: [31:28]op [27:24]pin [23:16]flags [15:0]operand  (lib/isa/isa.ml)
OP_SET, OP_WAITPIN = 1, 6
V_LOW, V_HIGH, V_HIZ = 0, 1, 2

def _enc(op, pin, flags, operand):
    return ((op & 0xF) << 28) | ((pin & 0xF) << 24) | ((flags & 0xFF) << 16) | (operand & 0xFFFF)

def SET(pin, val, delay=0):
    return _enc(OP_SET, pin, val, delay)

def WAITPIN(pin, level):
    return _enc(OP_WAITPIN, pin, level & 1, 0)


def i2c_write_prog(addr7, data, g=30, hg=15):
    """A one-byte I2C write as a controller program on the frozen ISA, open-drain
    on SCL=pin8 / SDA=pin9.  START, address byte (addr<<1|W), data byte, STOP --
    mirroring the generator in test/i2c_stress; a 1 => release (HiZ, pull-up
    high), 0 => drive low.  Zero-padded to 64 words to fill program memory."""
    scl, sda = SCL_PIN, SDA_PIN
    p = []
    def do_bit(bit):                              # 3 instr/bit (no in-byte stretch)
        v = V_HIZ if bit else V_LOW
        p.append(SET(sda, v, hg))                 # data valid while SCL low
        p.append(SET(scl, V_HIZ, g))              # release SCL high; device samples here
        p.append(SET(scl, V_LOW, hg))             # SCL low
    def do_byte(b):
        for k in range(8):
            do_bit((b >> (7 - k)) & 1)
    def do_ack():                                 # 9th clock, SDA released for the device
        p.append(SET(sda, V_HIZ, hg))
        p.append(SET(scl, V_HIZ, g))
        p.append(SET(scl, V_LOW, hg))
    # START: SDA falls while SCL high
    p.append(SET(scl, V_HIZ, 0))
    p.append(SET(sda, V_HIZ, g))
    p.append(SET(sda, V_LOW, g))
    p.append(SET(scl, V_LOW, g))
    # address byte (write) + ACK.  The device does NOT clock-stretch between the
    # address ACK and the data byte, so no resync pulse here (an extra SCL edge
    # would be sampled as a spurious leading data bit).
    do_byte((addr7 << 1) | 0)
    do_ack()
    # data byte + ACK
    do_byte(data & 0xFF)
    do_ack()
    # STOP: SDA rises while SCL high
    p.append(SET(sda, V_LOW, hg))
    p.append(SET(scl, V_HIZ, g))
    p.append(SET(sda, V_HIZ, g))
    assert len(p) <= MEM_WORDS, f"I2C program is {len(p)} words, exceeds {MEM_WORDS}"
    return p + [0] * (MEM_WORDS - len(p))       # pad silent NOPs to fill memory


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
    dut.ui_in.value = ui(cs_n=1)
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 4)

    dut._log.info("Loading I2C-write program over the SPI host port")
    dut.ui_in.value = ui(cs_n=0)
    for w in words:
        await spi_word(dut, w)
    dut.ui_in.value = ui(cs_n=1)
    await ClockCycles(dut.clk, 4)

    dut._log.info("Switching to run mode")
    dut.ui_in.value = ui(run=1)


@cocotb.test()
async def test_i2c_cocotbext_oracle(dut):
    """Confirm the emitted I2C write with the external cocotbext-i2c I2cMemory.

    The device is an independent, reactive target on the open-drain bus; the
    chip is the controller.  Agreement on the stored byte -- the device sharing
    no code with the on-chip generator -- is the E11 cross-check for I2C."""
    # Attach the third-party device BEFORE anything is driven. It reads the
    # resolved bus (scl_bus/sda_bus) and pulls low via its own open-drain
    # drivers (model_scl_o/model_sda_o). size=1 => no memory-pointer byte, so a
    # 2-byte (addr+data) write lands the data at offset 0.
    mem = I2cMemory(
        sda=dut.sda_bus, sda_o=dut.model_sda_o,
        scl=dut.scl_bus, scl_o=dut.model_scl_o,
        addr=DEV_ADDR, size=1,
    )

    words = i2c_write_prog(DEV_ADDR, DATA_BYTE)
    await load_and_run(dut, words)

    # Let the controller drive the full transaction; the device decodes on its
    # own edge-driven schedule.
    await ClockCycles(dut.clk, 6000)

    got = mem.read_mem(0, 1)[0]
    dut._log.info(
        f"cocotbext-i2c I2cMemory @0x{DEV_ADDR:02X} stored 0x{got:02X} "
        f"(firmware wrote 0x{DATA_BYTE:02X})")
    assert got == (DATA_BYTE & 0xFF), (
        f"I2C oracle mismatch: I2cMemory holds 0x{got:02X}, "
        f"expected 0x{DATA_BYTE:02X}")
    dut._log.info("E11 I2C oracle PASS: an independent (cocotbext-i2c) device "
                  "decoded the emitted I2C write and stored the correct byte")
