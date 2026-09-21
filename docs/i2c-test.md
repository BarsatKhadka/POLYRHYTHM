# Testing the architecture against I2C

The design so far, tested by writing a real I2C transaction in the real instruction
encoding. I2C is the hardest of the first three: it needs turnaround, branching on a pin,
stalling on a pin, and framing that is not part of the bit loop.

**Three questions:** does it fit, does it hit timing, and does it need anything we do not
have?

Numbers: I2C standard mode, 100 kHz, 50 MHz clock -> **500 cycles per bit**, half-period
250 cycles.

---

## The program — write one byte to device 0x48

    ; ---------- START ----------
     0:  SET   sda, 1  [250]    ; release SDA (pull-up takes it high)
     1:  SET   scl, 1  [250]    ; release SCL -- bus now idle
     2:  SET   sda, 0  [250]    ; START: SDA falls while SCL is HIGH
     3:  SET   scl, 0  [250]    ; SCL low, ready for data

    ; ---------- address byte: 0x48<<1 | write = 0x90 ----------
     4:  LOAD  0x90
     5:  SETC  7                ; 8 bits
    bit1:
     6:  SHIFT sda              ; next bit onto SDA, while SCL is low
     7:  SET   scl, 1  [250]    ; release SCL
     8:  WAITPIN scl, 1         ; did it actually go high? (clock stretching)
     9:  SET   scl, 0  [250]    ; pull SCL low
    10:  BRNZ  bit1

    ; ---------- ACK ----------
    11:  SET   sda, 1           ; release SDA -- slave's turn to talk
    12:  SET   scl, 1  [250]    ; release SCL
    13:  WAITPIN scl, 1
    14:  BRPIN sda, 1, nack     ; HIGH = nobody answered
    15:  SET   scl, 0  [250]

    ; ---------- data byte ----------
    16:  LOAD  data
    17:  SETC  7
    bit2:
    18:  SHIFT sda
    19:  SET   scl, 1  [250]
    20:  WAITPIN scl, 1
    21:  SET   scl, 0  [250]
    22:  BRNZ  bit2

    ; ---------- ACK ----------
    23:  SET   sda, 1
    24:  SET   scl, 1  [250]
    25:  WAITPIN scl, 1
    26:  BRPIN sda, 1, nack
    27:  SET   scl, 0  [250]

    ; ---------- STOP ----------
    28:  SET   sda, 0  [250]    ; SDA low while SCL is low
    29:  SET   scl, 1  [250]    ; release SCL
    30:  SET   sda, 1  [250]    ; STOP: SDA rises while SCL is HIGH

    nack:
    31:  ...

**31 instructions.**

---

## Result 1: it fits

    31 instructions of 512 available     6%

Every protocol we might write, together, is maybe 200 instructions. No pressure at all.

## Result 2: timing is trivially met

    5 instructions per bit (SHIFT, SET, WAITPIN, SET, BRNZ)
    500 cycles available per bit
    -> 100x headroom

I2C is the **most complex to express and the easiest to fit**. Being slow is what makes it
forgiving.

## Result 3 (the real one): a conflict between running ahead and reacting

**This is what the test was for.**

The whole point of the edge queue is that the program runs ahead, fills the queue, and the
hardware plays it out later. But look at instruction 14:

    BRPIN sda, 1, nack     ; branch on what SDA reads *right now*

If the program has run ahead and the queue holds 10 pending appointments, then the program
is mentally at time T+5000 while the **pins are still at time T**. Asking "what does SDA
read right now" is meaningless -- the edge the program is asking about has not been played
out yet.

Same for `WAITPIN`: waiting for SCL to go high is nonsense if the instruction that releases
SCL is still sitting in the queue.

### Why this is not fatal

**Running ahead and reacting are wanted by different protocols.**

| | wants to run ahead | needs to react |
|---|---|---|
| Ethernet (2 cyc/bit) | **yes, essential** | no |
| USB (33 cyc/bit) | **yes** | a little |
| SPI (50 cyc/bit) | helpful | no |
| UART (434 cyc/bit) | not needed | no (TX) |
| **I2C (500 cyc/bit)** | **not needed** | **yes, constantly** |

The protocols that must react are the slow ones, which have no need to run ahead. The
protocols that must run ahead are the fast ones, which are pure output schedules.

### The fix: `BRPIN` and `WAITPIN` are sync points

Define both to **drain the queue first**:

    BRPIN / WAITPIN:
       1. wait until the edge queue is empty
       2. now the pins really are at the program's notion of "now"
       3. read the pin and act

Costs nothing when the queue is already short (I2C), and the fast protocols never execute
these instructions, so they are never slowed by them.

**This is a genuine architectural rule that only appeared by writing a real program**, and
it is the kind of thing that is very expensive to discover after the RTL is written.

---

## Result 4: the two byte-loops are identical

Instructions 4-10 and 16-22 are the same code with a different byte. So are the two ACK
blocks (11-15 and 23-27). A real I2C transfer writing N bytes would repeat them N times.

Options:
1. **Leave it.** Unrolling costs ~7 instructions per extra byte; at 512 available that is
   affordable for small transfers and keeps the machine simple.
2. **Add `CALL` / `RET`.** Saves the duplication but needs somewhere to keep the return
   address -- one register at minimum, a small stack for nesting.
3. **Outer loop over a byte count.** Needs a *second* counter, because the inner bit loop
   already owns the first one.

Option 3 is the cheapest real fix and points at a concrete requirement: **at least two loop
counters.** UART and SPI need one; I2C with a multi-byte payload needs two.

---

## Findings to fold into the design

| # | finding | action |
|---|---|---|
| 1 | 31 instructions, 6% of memory | no action -- plenty of room |
| 2 | 5 instructions per bit vs 500 available | no action |
| 3 | **running ahead conflicts with reacting to a pin** | **define `BRPIN`/`WAITPIN` as queue-drain sync points** |
| 4 | nested loops need a second counter | **two loop counters, not one** |
| 5 | an appointment must name *which* pin | the queue entry is `(delta_t, pin, value)`, not `(delta_t, value)` -- I2C drives two pins interleaved |

Nothing needed a new verb. The seven still hold.
