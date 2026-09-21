# Testing the architecture against the remaining protocols

UART, SPI and I2C validated the core. These five test whether it *generalises* -- and
whether the rules discovered (sync, sustained throughput, scheduled sampling) hold up.

Earlier paper analysis in `verbs.md` predicted no new verbs. That was before the queue
model existed. This is the re-check against the real architecture.

---

## JTAG — passes unchanged

TCK, TMS, TDI, TDO. Master clocks it. Structurally SPI with one extra control pin.

    bit:  SHIFT tdi  {tck=0}     ; data out, sample TDO, clock low
          BRNZ  A, bit {tck=1}   ; clock high

**2 instructions per bit**, same as SPI. TMS is a plain `SET` whenever the TAP state machine
needs steering -- and that state machine is firmware, a sequence of TMS values, not hardware.

Typical JTAG runs at 1-10 MHz, so 2 instructions against 5-50 cycles/bit is comfortable.
Nothing new. **Confirms JTAG as the Phase 8 "add a protocol with the architecture frozen"
demo.**

---

## SWD — finds a real gap

SWCLK plus a **bidirectional SWDIO**, push-pull (not open-drain), with turnaround between
the request and response phases, a 3-bit ACK to read, and parity.

Turnaround, ACK and parity are all covered. But:

> **How do you release a push-pull pin?**

In open-drain mode `SET pin, 1` means *release* -- that is what made I2C free. In
**push-pull** mode `SET pin, 1` means *drive high*, and there is no encoding for "stop
driving at all".

SWD and USB both need push-pull with turnaround, so this is a genuine hole.

### Fix: `SET` takes three states, not two

    SET pin, 0     drive low
    SET pin, 1     drive high   (or release, in open-drain mode)
    SET pin, Z     release -- high-Z, stop driving

Two bits in the flags field, which has eight. Costs nothing, and it keeps the pin mode as
config rather than adding a mode-switch instruction to the hot path.

*Rejected alternative:* temporarily switch the pin to open-drain and `SET 1`. That needs a
config write mid-transfer -- more instructions and more state.

---

## PS/2 — the device owns the clock

11-bit frame: start, 8 data, odd parity, stop. The **device** supplies the clock, so the
chip follows rather than leads.

    WAITPIN clk, 0      ; wait for the device's falling edge
    SHIFT   data        ; sample on it

### Finding: clock-follower protocols are fully synchronous

`WAITPIN` is a sync point -- it drains the queue. A protocol that waits on an external clock
**every bit** therefore never gets to run ahead at all. The queue buys it nothing.

That is fine here: PS/2 runs at 10-16 kHz, i.e. 3,000+ cycles per bit. But it is worth
stating as a category:

| the chip... | queue helps? | examples |
|---|---|---|
| generates the timing | **yes** | UART TX, SPI, I2C, USB, Ethernet |
| follows an external clock | **no -- syncs every bit** | PS/2, SPI *slave* mode, JTAG slave |

Every clock-follower protocol in the set is slow, so the two never conflict. But a fast
clock-follower would be a genuine problem for this architecture, and that should be said out
loud rather than discovered later.

### Better: PS/2 RX through the capture FIFO

Exactly as with UART RX -- let the capture FIFO timestamp the edges autonomously and
reconstruct afterwards. No per-bit stalling, no sync, and the sequencer stays free.

**Two protocols now independently point at the same answer: receive belongs on the capture
path, not the instruction path.**

---

## USB low-speed — passes, conditionally

33 cycles/bit. Needs NRZI, bit stuffing, CRC5/CRC16, SE0 end-of-packet, and turnaround.

**Throughput check.** With the transforms in hardware the inner loop is the same 2-4
instructions as SPI, against 33 cycles. Comfortable. Without them -- checking the stuff
counter, computing NRZI and updating a CRC in software -- it is nowhere close.

> **USB passes if and only if the shift-path socket exists.** This is the arithmetic that
> makes the socket load-bearing rather than a nice-to-have.

**Sync check.** Within a packet USB is a pure output schedule, so the queue works. Between
packets the chip waits for a response, which is a sync point -- and there is ample time
there. No conflict.

**Turnaround check.** D+/D- are push-pull and shared with the host, so this needs the
`SET pin, Z` from SWD above. Same fix covers both.

**SE0 check.** End-of-packet drives *both* D+ and D- low, so the two pins need independent
control -- they are not simply complementary. The queue entry names its pin, so two
appointments express it. Already covered.

---

## CAN — arbitration, and the one thing nothing else needs

Dominant/recessive signalling is exactly open-drain semantics -- already covered. Bit
stuffing (after 5 identical bits) and CRC15 go in the socket alongside USB's.

**Arbitration** is the hard part. While sending its identifier, a node monitors the bus: if
it transmits recessive (1) but reads back dominant (0), a higher-priority node is talking
and it must stop transmitting **immediately**, mid-frame.

### Does the proposed answer survive the queue model?

`verbs.md` proposed exposing the read-back mismatch as a readable pseudo-pin, so the
existing verb covers it:

    BRPIN mismatch, 1, lost_arbitration

But `BRPIN` **syncs** -- so this drains the queue on every bit of the arbitration phase,
making that phase fully synchronous. Checking the budget:

    CAN at 1 Mbit/s, 50 MHz clock  ->  50 cycles per bit
    sync + read + branch           ->  a handful of cycles

Fits, with room. And arbitration is only the identifier field -- the rest of the frame is a
normal output schedule that can run ahead again.

**So the pseudo-pin answer holds.** No new verb. But note it depends on the mismatch being
computed in hardware at the moment the bit is driven, not by the sequencer -- the comparison
happens as the appointment plays out, which is the same place `sample_pin` already latches.

---

## Summary

| protocol | passes? | needs |
|---|---|---|
| JTAG | ✅ unchanged | nothing |
| SWD | ✅ **after `SET pin, Z`** | three-state `SET` |
| PS/2 | ✅ | nothing (RX better via capture) |
| USB LS | ✅ **conditionally** | the shift-path socket; three-state `SET` |
| CAN | ✅ | the socket; a hardware read-back mismatch flag |

**One new capability across all five:** `SET pin, Z`. Still **seven verbs** -- it is a new
*value*, not a new instruction.

## Findings to fold in

| # | finding | action |
|---|---|---|
| 1 | **`SET` needs three states: 0, 1, Z** | 2 bits in the flags field; required by SWD and USB |
| 2 | clock-follower protocols are fully synchronous | document the category; all current ones are slow, but a fast one would be a genuine limit |
| 3 | PS/2 RX, like UART RX, belongs on the capture path | reinforces capture-as-receiver as a general rule, not a UART trick |
| 4 | **USB passes only if the socket exists** | the socket is load-bearing; record the arithmetic |
| 5 | CAN's mismatch flag must be computed at appointment time | same place `sample_pin` latches -- one mechanism |
