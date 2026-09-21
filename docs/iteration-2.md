# Iteration 2 — edge-triggered appointments, and what fell out

Round 1 validated the core against nine protocols and found: the sync rule, two counters,
the pin and `sample_pin` fields, and three-state `SET`. It also found a limit worth
attacking rather than accepting:

> **Clock-follower protocols sync every bit, so the queue buys them nothing. Fine while
> every clock-follower in the set is slow -- but a fast one would be a genuine limit.**

This round fixes that, and the fix turns out to unlock a whole capability the design did
not have.

---

## The change: a trigger can be a time *or* an edge

The queue entry becomes

    (trigger, pin, value, sample_pin)

    trigger =  after Δt                 a time      -- what we had
            |  on edge of pin P         an event    -- new
            |  on edge of P, or Δt      whichever comes first (timeout)

Same queue, same time base, same playout hardware. One extra field and an edge detector per
pin -- and the capture FIFO already needs edge detectors, so the mechanism exists.

### Why this is the right shape

A clock-follower does not need to *generate* timing; it needs to *react* to someone else's
edges. The queue schedules output by time, so forcing a follower through `WAITPIN` was
using the wrong tool. Making the trigger polymorphic lets one mechanism serve both:

    master protocols  ->  time-triggered
    slave protocols   ->  edge-triggered

### SPI slave at full speed

    SETC  A, 7
    bit:  SHIFT mosi {on sck rising}     ; "when SCK rises, shift out and sample MISO"
          BRNZ  A, bit

The program queues eight edge-triggered appointments **in advance** and walks away. The
hardware fires them as the master's clock arrives.

    WAITPIN version:  2 instructions/bit, executed WHILE the bit happens  -> speed-limited
    edge-triggered:   2 instructions/bit, executed BEFORE the bits happen -> not limited

**No sync, no stalling, the program is not in the loop.**

### `WAITPIN` stays

Edges are for throughput; `WAITPIN` is for genuine **level** waits -- I2C clock stretching
is "has SCL actually reached high yet", which is a level, not an edge. `BRPIN` also stays
and still syncs, because a decision genuinely needs current state.

---

## What it unlocks: the chip can be a device, not just a master

| | master | slave |
|---|---|---|
| SPI | yes | **yes, now** |
| I2C | yes | **yes, now** |
| JTAG | yes | **yes, now** |
| PS/2 | -- | **yes, now** (the device always clocks) |

**I2C slave matters for the reverse-engineering story.** Pretending to be a sensor on
somebody's bus -- seeing what a master asks for, answering it -- is exactly the workbench
use case the challenge describes. Before this change the design could only ever be the
master.

---

## Re-test: I2C slave, and the three things it exposed

Slave mode is the real stress test, so it is worth walking through.

    1. detect START          (SDA falls while SCL is high)
    2. sample 8 address bits (on SCL rising edges)
    3. compare against our own address
    4. if it matches, ACK    (pull SDA low for one clock)
    5. otherwise ignore everything until STOP

### (a) START detection needs no new hardware

START is a *pattern*, not an edge: SDA falling **while SCL is high**. But that is exactly
an edge trigger plus a sample:

    SHIFT -- {on sda falling, sample scl}

If the sampled bit is 1, SCL was high, so that falling edge was a START. Existing
machinery, no protocol-specific detector, nothing added.

### (b) Address comparison needs a compare register — and `SET` needs a config space

Step 3 must compare the received byte against our address. There is no comparison
instruction and we do not want an eighth verb.

**Answer: reuse the pseudo-pin trick.** A `compare` config register holds the address; a
`match` pseudo-pin reads 1 when the shift register equals it:

    SET   cfg.compare, 0x48      ; config write
    BRPIN match, 0, not_for_us   ; existing verb, existing pseudo-pin mechanism

Which requires `SET` to reach **config registers** as well as pins. One flag bit selects the
address space:

    SET pin,  value  [delay]   ->  queue an appointment   (as before)
    SET cfg,  value            ->  write a config register, immediately

The `pin` field names which of 16 config registers; the 16-bit delay field carries the
value. **Still one verb**, two address spaces.

This also cleans up something previously vague: pin modes, shift direction, CPOL/CPHA,
transform select and pin assignment were all "config" with no stated way to write them.
Now there is one.

### (c) The response deadline is real but comfortable

The slave must decide and ACK within the next bit slot:

    I2C 100 kHz  ->  500 cycles to compare and queue the ACK
    I2C 400 kHz  ->  125 cycles

A sync, a compare and a queued appointment is a handful of cycles. Fits with room.

---

## A second gap the re-test exposed: `LOAD` needs sources

Previously "where does `LOAD` get its byte from?" was an open question. Working through CRC
answers it. After sending a USB or CAN payload the chip must transmit the **computed CRC**
-- so the CRC register has to be loadable into the shift register.

`LOAD` takes a 3-bit source field:

| source | used by |
|---|---|
| TX FIFO | normal transmit data, fed by the host |
| immediate (the 16-bit field) | constants: I2C addresses, USB SYNC, JTAG patterns |
| **CRC register** | **transmitting the CRC after a payload** |
| capture FIFO | replay, and reconstructing received bytes |
| shift register | re-sending the same value |

Five sources, 3 bits, fits in the flags field. No new verb.

---

## Full re-test against the changed design

| protocol | mode | verdict |
|---|---|---|
| UART TX | master | unchanged, 2 instr/bit vs 434 |
| UART RX | -- | capture path, unchanged |
| SPI master | master | unchanged, 2 instr/bit with side-set |
| **SPI slave** | **slave** | **now works at full speed** via edge triggers |
| I2C master | master | unchanged, 5 instr/bit vs 500 |
| **I2C slave** | **slave** | **now works** -- needs compare register + config writes |
| JTAG | master | unchanged |
| SWD | master | needs `SET pin, Z` (round 1) |
| PS/2 | slave | now edge-triggered rather than stalling |
| USB LS | both | needs the socket; conditional pass |
| CAN | both | needs the socket + mismatch flag |

**Eleven protocol roles. Still seven verbs.**

---

## Cumulative deltas from two rounds

| # | change | driven by |
|---|---|---|
| 1 | `BRPIN`/`WAITPIN` sync -- drain the queue | I2C ACK |
| 2 | two loop counters | multi-byte I2C |
| 3 | queue entry names its pin | I2C's interleaved SDA/SCL |
| 4 | queue entry has `sample_pin`; both halves optional | SPI MISO; UART RX |
| 5 | sustained throughput rule | 10 MHz SPI |
| 6 | capture FIFO is the receiver | UART RX, PS/2 RX |
| 7 | `SET pin, Z` -- three states | SWD, USB push-pull turnaround |
| 8 | **trigger may be a time or an edge** | **fast clock-followers; unlocks slave mode** |
| 9 | **`SET` also writes config registers** | **I2C slave address compare** |
| 10 | **`LOAD` takes a source field** | **transmitting a computed CRC** |

Seven verbs throughout. Every change has been a new *field* or *value*, never a new
instruction -- which is the sign the verb set was derived correctly.

---

## Still open after this round

1. **Ethernet streaming mode.** Rung 7 remains undesigned. 2 cycles/symbol at 40 MHz beats
   any instruction count, so it needs the queue fed by hardware rather than the sequencer.
2. **How much arithmetic?** The compare register handles equality. UART RX reconstruction
   needs division; auto-discovery needs a GCD. Still the open ALU question.
3. **Queue depth**, now that entries are wider (trigger type + edge source).
4. **`CALL`/`RET`** for repeated byte loops.
