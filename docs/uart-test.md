# Testing the architecture against UART

TX is expected to be trivial. **RX is the interesting half** -- it is the first protocol
where the chip does not control when things happen, and it is where the capture FIFO stops
being a novelty feature and becomes load-bearing.

115200 baud @ 50 MHz -> **434 cycles per bit**, half-bit 217.

---

## UART TX

    0:  LOAD  data
    1:  SETC  A, 7
    2:  SET   tx, 0  [434]      ; start bit
    bit:
    3:  SHIFT tx     [434]      ; 8 data bits, LSB first
    4:  BRNZ  A, bit
    5:  SET   tx, 1  [434]      ; stop bit

**6 instructions, 2 per bit, against 434 cycles available.** Passes with 200x headroom.
Nothing new. This is the same program built in silicon in Phase 1.

---

## UART RX

The receiver has no clock line. It gets exactly one synchronisation point -- the falling
edge of the start bit -- and must then *predict* where the following nine bit-centres are.
Standard practice: after the edge, wait **half** a bit period to land mid-start-bit, then
sample every **full** bit period.

           start bit        bit 0          bit 1
        ┌──────────────┬──────────────┬──────────────┐
        │      x       │      x       │      x       │   x = sample point
        └──────────────┴──────────────┴──────────────┘
           ^      ^
         edge   wait 217        then 434 each time

### The program

    0:  WAITPIN rx, 0           ; sync: stall until the start bit's falling edge
    1:  SETC  A, 6              ; 7 more bits after the first
    2:  SHIFT rx     [651]      ; first sample: 217 (half) + 434 (one bit) = mid bit 0
    bit:
    3:  SHIFT rx     [434]      ; bits 1-7, each at mid-bit
    4:  BRNZ  A, bit
    5:  BRPIN rx, 0, framing_error   ; stop bit must be high

**6 instructions.**

### Result: the delay field expresses the half-bit offset directly

The awkward part of every UART receiver -- "wait half a bit, then whole bits" -- is a
single number in the first appointment, `[651]`. No special case, no separate half-bit
timer, no second counter. It falls out of timing-as-data.

### Result: an appointment may drive, sample, or both

`SHIFT rx` drives nothing -- UART RX is receive-only. So the queue entry is

    (delta_t, pin = none, value = none, sample_pin = rx)

All three combinations are legal and needed:

| drives | samples | example |
|---|---|---|
| yes | no | UART TX, I2C SCL |
| no | **yes** | **UART RX** |
| yes | yes | SPI (drive SCK, sample MISO on the same edge) |

*(Extends the `spi-test.md` finding: the drive half is optional too.)*

---

## The real finding: full duplex needs no second sequencer

A full UART transmits and receives **simultaneously**. There is one sequencer. TX is a
schedule the chip controls; RX starts at an instant the chip cannot predict. A single
program cannot both play out a TX schedule and sit in `WAITPIN` for a start bit.

PIO's answer is to spend a **second state machine** on it -- their datasheet says exactly
this: *"using multiple state machines to run different parts of the same interface, e.g. TX
and RX side of a UART"*. That is real area, duplicated registers and a second program.

### Our answer: the capture FIFO *is* the receiver

The capture FIFO already timestamps every edge on a pin, autonomously, with no instruction
executing. So RX needs no real-time attention at all:

    RX pin ──► capture FIFO ──► [ t=0 fell, t=434 rose, t=1302 fell, ... ]

The sequencer can be busy transmitting the whole time. Afterwards -- or between bytes, or
whenever -- it reads the timestamps and reconstructs the byte by arithmetic: divide each
interval by the bit period to learn how many identical bits it represents.

**This removes the need for a second sequencer**, which is a direct area win over PIO, and
it comes from a block that was already being built for the logic-analyser feature.

### And it is more accurate

A polled `WAITPIN` detects the start edge within one cycle -- 1 in 434, about 0.23% error,
which then accumulates over ten bit periods. A capture timestamp records the edge
*exactly*, so the bit centres are computed from a precise origin rather than a rounded one.

Same mechanism, better numbers.

### The cost

Reconstruction is arithmetic: interval / bit-period. That means either a divider (area) or
a shift-and-compare loop in firmware (instructions). At 434 cycles per bit there are
thousands of spare cycles per byte, so firmware is fine here -- but it is a real dependency
on the sequencer having enough arithmetic to do it, and it should be checked when the ALU
question is settled.

---

## Findings to fold in

| # | finding | action |
|---|---|---|
| 1 | TX: 6 instructions, 2 per bit vs 434 | none |
| 2 | RX: half-bit offset is just a delay value | none -- it already works |
| 3 | **an appointment may drive, sample, or both** | make both halves of the queue entry optional |
| 4 | **the capture FIFO is the receiver; no second sequencer needed** | record as a headline design decision and an area win vs PIO |
| 5 | capture timestamps beat polled edge detection for RX accuracy | prefer the capture path for any receive |
| 6 | reconstruction needs interval/bit-period arithmetic | check against the open ALU question |

Still **no new verbs.** Seven, across UART TX, UART RX, SPI and I2C.
