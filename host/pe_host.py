#!/usr/bin/env python3
"""pe_host.py -- TT-SDK-style host driver for the PE-Chip.

The host talks to the chip ONLY through its pins. The same driver works against
a real TinyTapeout demo board or the Verilated model: swap the `PinBridge` for a
board back-end and every operation below is unchanged. All PE-Chip host-side
logic (SPI firmware load, run, RX/telemetry read-back, reprogram-after-deselect)
lives here; the DUT is driven exclusively via set-inputs / step-clock / get-
outputs.

Host pin map (from src/pe_soc.v, ui_in bits):
    [0] host_sck   [1] host_mosi   [2] host_cs   [3] run
    [4] rx_read_en [5] rx_advance
    [6] serial src-select (A4: 0=RX head, 1=program checksum)
    [7] serial-read/status select
A4 read-back has two faces, both under run=1:
    * parallel : ui[4]=1, ui[7]=0 -> RX head word on {uio_out, uo_out}
    * status   : ui[4]=1, ui[7]=1 -> A13 status word on uo_out (bit1 = rx_overflow)
    * serial   : ui[4]=0, ui[7]=1 -> one MISO pin uo_out[7] streams the selected
                 16-bit word (RX head data or program checksum) MSB-first, one bit
                 per ui[0] (serial clock) rising edge; ui[5] rising latches/advances.
                 uo_out[6] mirrors the sticky rx_overflow flag in this mode.
uio_in[7:0] == protocol pins 8..15 (free input byte, used as sampled data here).

SPDX-License-Identifier: Apache-2.0
"""
import subprocess

# ui_in bit positions
SCK, MOSI, CS, RUN, RX_READ, RX_ADV = 0, 1, 2, 3, 4, 5
SR_SEL, SR_EN = 6, 7          # A4 serial read-back: source-select, domain enable


class PinBridge:
    """Abstract pin interface to one chip instance.

    Holds the current drive state of every input and the last-sampled outputs.
    `tick()` applies the inputs and advances the DUT by one clock. This is the
    ONLY thing that touches the DUT; a board back-end would reimplement just
    this class.
    """

    def __init__(self, exe):
        self.proc = subprocess.Popen(
            [exe], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            text=True, bufsize=1)
        self.ui = 0          # ui_in drive state
        self.uio = 0         # uio_in drive state
        self.rstn = 0        # rst_n
        self.ena = 1
        self.uo = 0          # last uo_out
        self.uoio = 0        # last uio_out
        self.oe = 0          # last uio_oe

    # ---- pin accessors ----
    def set_ui(self, bit, val):
        self.ui = (self.ui | (1 << bit)) if val else (self.ui & ~(1 << bit))

    def set_uio_byte(self, v):
        self.uio = v & 0xFF

    def set_rstn(self, v):
        self.rstn = 1 if v else 0

    # ---- clock ----
    def tick(self, n=1):
        for _ in range(n):
            self.proc.stdin.write(f"{self.ui} {self.uio} {self.rstn} {self.ena}\n")
            self.proc.stdin.flush()
            reply = self.proc.stdout.readline().split()
            self.uo, self.uoio, self.oe = int(reply[0]), int(reply[1]), int(reply[2])

    @property
    def pins_word(self):
        """The 16-bit value presented on {uio_out, uo_out}."""
        return (self.uoio << 8) | self.uo

    def close(self):
        try:
            self.proc.stdin.write("q\n")
            self.proc.stdin.flush()
        except Exception:
            pass
        self.proc.wait(timeout=5)


class PeHost:
    """TT-SDK-style operations over a PinBridge."""

    def __init__(self, bridge):
        self.b = bridge

    # --- lifecycle ---
    def reset(self):
        """Hold rst_n low with the chip deselected, then release."""
        self.b.ui = 0
        self.b.set_ui(CS, 1)      # deselect during reset
        self.b.set_rstn(0)
        self.b.tick(6)
        self.b.set_rstn(1)
        self.b.tick(2)

    def select(self):
        self.b.set_ui(CS, 0)
        self.b.tick(2)

    def deselect(self):
        self.b.set_ui(CS, 1)
        self.b.tick(2)

    # --- firmware load (SPI, 32-bit words MSB-first, run=0) ---
    def load_firmware(self, words):
        """Bit-bang each 32-bit word MSB-first on sck rising edges.

        Mirrors the board/RTL SPI sequence (rtl/pe_soc_a3_tb.v spi_bit): set
        mosi, one idle clock with sck low, raise sck (held for the 2-flop
        synchroniser + rising-edge detect), then lower it.
        """
        assert not (self.b.ui >> RUN) & 1, "must be in load mode (run=0)"
        for w in words:
            for bit in range(31, -1, -1):
                self.b.set_ui(MOSI, (w >> bit) & 1)
                self.b.set_ui(SCK, 0)
                self.b.tick(1)            # mosi valid, sck low
                self.b.set_ui(SCK, 1)
                self.b.tick(3)            # sck high -> one synchronised rising edge
                self.b.set_ui(SCK, 0)
                self.b.tick(3)            # sck low

    # --- run ---
    def run(self, settle=4):
        self.b.set_ui(SCK, 0)
        self.b.set_ui(MOSI, 0)
        self.b.set_ui(RUN, 1)
        self.b.tick(settle)

    def run_ticks(self, n):
        self.b.tick(n)

    def halt(self):
        """run=0 clears the sequencer/PIFO/time-base (seq_clear)."""
        self.b.set_ui(RUN, 0)
        self.b.tick(2)

    # --- RX / telemetry read-back (A4 parallel port, ui[4]=read, ui[5]=advance) ---
    def read_rx(self, count):
        """Read `count` FIFO words off the pins, popping between each.

        The RTL has no FIFO-depth pin, so the caller states how many entries the
        loaded program produced (verify-by-behaviour; see README honest scope).
        """
        words = []
        self.b.set_ui(RX_READ, 1)
        self.b.tick(4)                    # let ui[4] cross the 2-flop synchroniser
        for _ in range(count):
            self.b.tick(2)                # settle head on the pins
            words.append(self.b.pins_word)
            # advance (pop): a single synchronised rising edge on ui[5]
            self.b.set_ui(RX_ADV, 1)
            self.b.tick(4)
            self.b.set_ui(RX_ADV, 0)
            self.b.tick(4)
        self.b.set_ui(RX_READ, 0)
        self.b.tick(2)
        return words

    def observe_output(self):
        """Read the driven protocol output byte (uo_out) with read-back off."""
        self.b.set_ui(RX_READ, 0)
        self.b.set_ui(SR_EN, 0)
        self.b.set_ui(SR_SEL, 0)
        self.b.tick(2)
        return self.b.uo

    # --- A4 SERIAL read-back (few-wire host: one MISO pin = uo_out[7]) ---
    def _enter_serial(self, checksum):
        """Select the serial read domain (run=1 & ui[7]=1 & ui[4]=0)."""
        self.b.set_ui(RX_READ, 0)                  # ui[4]=0: not the parallel port
        self.b.set_ui(SCK, 0)
        self.b.set_ui(RX_ADV, 0)
        self.b.set_ui(SR_SEL, 1 if checksum else 0)  # ui[6]: 1=checksum, 0=RX head
        self.b.set_ui(SR_EN, 1)                    # ui[7]=1: serial domain
        self.b.tick(6)                             # settle through the input syncs

    def _leave_serial(self):
        self.b.set_ui(SR_EN, 0)
        self.b.set_ui(SR_SEL, 0)
        self.b.tick(2)

    def _serial_latch(self):
        """ui[5] rising: latch the selected word into the shifter (RX: also pop)."""
        self.b.set_ui(RX_ADV, 1)
        self.b.tick(4)
        self.b.set_ui(RX_ADV, 0)
        self.b.tick(4)

    def _serial_shift16(self):
        """Shift 16 bits out of the MISO pin uo_out[7], MSB first."""
        val = 0
        for k in range(16):
            self.b.tick(1)                         # MISO = current shifter MSB
            val = ((val << 1) | ((self.b.uo >> 7) & 1)) & 0xFFFF
            if k < 15:                             # one serial-clock rising edge -> shift
                self.b.set_ui(SCK, 1)
                self.b.tick(3)
                self.b.set_ui(SCK, 0)
                self.b.tick(3)
        return val

    def read_checksum(self):
        """H1: read the 16-bit folded program-memory checksum back serially."""
        self._enter_serial(checksum=True)
        self._serial_latch()                       # latch csum16 (no FIFO pop for checksum)
        v = self._serial_shift16()
        self._leave_serial()
        return v

    def read_rx_serial(self, count):
        """Read `count` RX FIFO words out serially (latch+pop each, MSB-first)."""
        self._enter_serial(checksum=False)
        words = []
        for _ in range(count):
            self._serial_latch()                   # latch head and advance to next
            words.append(self._serial_shift16())
        self._leave_serial()
        return words

    def read_overflow(self):
        """Read the sticky rx_overflow flag from the A13 status word (uo_out[1])."""
        self.b.set_ui(RX_READ, 1)                  # ui[4]=1 & ui[7]=1 -> status word
        self.b.set_ui(SR_EN, 1)
        self.b.tick(4)
        ov = (self.b.uo >> 1) & 1
        self.b.set_ui(RX_READ, 0)
        self.b.set_ui(SR_EN, 0)
        self.b.tick(2)
        return ov

    @staticmethod
    def program_checksum(words):
        """The expected checksum: 16-bit XOR-fold of all loaded 32-bit words."""
        x = 0
        for w in words:
            x ^= (w & 0xFFFFFFFF)
        return (x & 0xFFFF) ^ ((x >> 16) & 0xFFFF)

    # --- reprogram after deselect ---
    def reload(self, words):
        """Prove reprogram-after-deselect: deselect, drop to load mode (which
        clears the engine and resets the load address), reselect, load the new
        firmware, deselect, and run it."""
        self.deselect()
        self.halt()                       # run=0: seq_clear + stop
        self.b.set_rstn(0)                # reset load_addr back to 0
        self.b.tick(4)
        self.b.set_rstn(1)
        self.b.tick(2)
        self.select()
        self.load_firmware(words)
        self.deselect()
        self.run()
