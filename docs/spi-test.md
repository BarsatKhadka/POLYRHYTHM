# Testing the architecture against SPI

I2C tested the *reacting* side and produced the sync rule. SPI is the opposite stress: it
**wants to run ahead**, and it is the first protocol fast enough to threaten the
instruction budget.

Mode 0 (CPOL=0 clock idle low, CPHA=0 sample on the rising edge), MSB first, one byte.

    1 MHz SPI  @ 50 MHz clock ->  50 cycles/bit
   10 MHz SPI  @ 50 MHz clock ->   5 cycles/bit   <- the interesting case

---

## The program

    ; ---------- select ----------
    0:  SET   cs, 0   [25]

    ; ---------- 8 bits ----------
    1:  LOAD  data
    2:  SETC  A, 7
    bit:
    3:  SHIFT mosi              ; bit onto MOSI, sample MISO
    4:  SET   sck, 1  [25]      ; rising edge -- slave samples, we sample
    5:  SET   sck, 0  [25]      ; falling edge
    6:  BRNZ  A, bit

    ; ---------- deselect ----------
    7:  SET   cs, 1   [25]

**8 instructions.** Four per bit.

### With side-set

Two of the four instructions exist only to toggle SCK. Folding the pin write into the
other instructions as a side effect:

    bit:
    3:  SHIFT mosi  {sck=0}     ; new bit onto MOSI, SCK falls
    4:  BRNZ  A, bit {sck=1}    ; SCK rises, loop

**Two instructions per bit**, and the setup-time worry is resolved: MOSI changes on the SCK
*falling* edge and is therefore stable well before the rising edge the slave samples on.

---

## Result 1: it fits

    8 instructions of 512     1.6%

## Result 2 (new rule): sustained throughput

This is the finding SPI was worth doing for. At 10 MHz:

    5 cycles available per bit
    4 instructions per bit (naive version), each 1 cycle

The program produces 5 cycles of wire time for every 4 cycles it spends executing, so it
gains 1 cycle of runway per bit and stays ahead indefinitely. It works.

But invert it -- 6 instructions for a 5-cycle bit -- and the program *loses* a cycle per
bit. The queue drains, and once empty the wire stalls. The queue absorbs **bursts**, never
a **sustained deficit**.

> **Sustained throughput rule: instructions-per-bit must be <= cycles-per-bit.**
> The queue buys burst tolerance, not free throughput.

Checked across the set:

| protocol | cycles/bit | instructions/bit | sustainable? |
|---|---|---|---|
| I2C 100 kHz | 500 | 5 | yes, 100x over |
| UART 115200 | 434 | 2 | yes |
| SPI 1 MHz | 50 | 4 | yes |
| **SPI 10 MHz** | **5** | **4** naive / **2** side-set | **yes, but side-set matters** |
| USB LS | 33 | ~4 + hardware encoding | yes, *if* NRZI/stuff/CRC are hardware |
| Ethernet 10M | 2 (at 40 MHz) | any | **no** -- needs the streaming mode |

**Side-set is not a nicety at 10 MHz; it is what makes the protocol sustainable.** And the
Ethernet row is the honest statement of why rung 7 is a different execution mode rather
than another transform.

## Result 3 (new requirement): input sampling must be schedulable

The bigger finding, and it is a hole in the design as written.

`SHIFT mosi` both drives MOSI *and* samples MISO. But **when** is MISO sampled? For mode 0
it must be on the SCK **rising edge** -- an exact instant.

Under the queue model the instruction executes early and the edge plays out later. So the
sample cannot happen when the instruction runs; it has to happen when the appointment
plays out. Yet in I2C, `BRPIN` reads a pin *at the moment the instruction runs*, after a
sync.

Two different kinds of input, and the design only had one:

| | when | used by |
|---|---|---|
| **synchronous read** | at instruction time, after draining the queue | I2C ACK, clock stretching |
| **scheduled sample** | at appointment time, as the edge plays out | SPI MISO, any fast protocol |

### The fix: an appointment can drive *and* sample

Extend the queue entry:

    (delta_t, pin, value, sample_pin)

At the appointed instant the hardware drives `pin` to `value` **and**, if `sample_pin` is
set, latches that pin into the shift register. One appointment, both actions, same instant.

This is exactly right for SPI: the same edge that the slave samples our MOSI on is the edge
we sample their MISO on. It is one physical event, so it should be one queue entry.

    SHIFT mosi {sck=1}  ->  appointment: "at T, drive SCK high AND sample MISO"

It also keeps the `BRPIN` sync rule intact -- that remains the *other* kind of input, for
when a decision depends on what was read.

## Result 4: queue depth is set by the inter-byte gap

Within a byte, SPI keeps up comfortably. The queue drains during the **gap between bytes**,
where the program must `LOAD` the next byte, reset the counter and branch:

    ~3-4 instructions of overhead, during which the wire still wants edges

At 10 MHz that gap is ~4 cycles of catching up, so a handful of queue entries covers it. A
16-entry queue holds 8 bits' worth of SPI edges -- a whole byte of runway. Adequate.

---

## Findings to fold in

| # | finding | action |
|---|---|---|
| 1 | 8 instructions, 1.6% of memory | none |
| 2 | **sustained throughput rule** | document it; it is the test every future protocol must pass |
| 3 | **two kinds of input: synchronous read vs scheduled sample** | **queue entry becomes `(delta_t, pin, value, sample_pin)`** |
| 4 | side-set is load-bearing at 10 MHz, not cosmetic | keep it in the encoding's flag bits |
| 5 | queue depth is set by the inter-byte gap, not the bit rate | ~16 entries is adequate |

Still **no new verbs.** The seven hold across UART, SPI and I2C.
