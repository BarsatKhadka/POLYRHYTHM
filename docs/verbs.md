# Verbs

The ISA, derived from the protocols rather than invented. Each verb has to be traceable
to a protocol step that needs it. **A verb with no protocol behind it does not belong here.**

Method: write the protocol as numbered plain-English steps -> ask what the smallest thing
that does each step is -> collect the verbs -> write the program -> look at what repeats ->
each repetition becomes a hardware feature, and note *what it deletes*.

Status: **UART TX, SPI and I2C done -- seven verbs cover all three.**
Next: JTAG/SWD/PS-2 on paper (expected to add nothing), then USB/CAN (expected to need the
encoding layer), then draft the bit-level encoding.

---

## The verb list so far

Seven verbs. UART, SPI and I2C are all expressible.

| verb | operands | what it does | first needed by |
|---|---|---|---|
| `SET` | pin, value, [delay] | drive a pin to a constant | UART idle / start / stop bit |
| `SHIFT` | pin, [delay] | one bit out of the shift register onto a pin, one bit in from a pin, same edge | UART data bits; made bidirectional by SPI |
| `LOAD` | ? | get a byte into the shift register | UART — **source is an open question** |
| `SETC` | **counter**, n | load a loop counter | UART "8 bits" |
| `BRNZ` | **counter**, target, [delay] | decrement, branch if not zero | UART bit loop |
| `BRPIN` | pin, level, target | **sync, then** branch on what a pin reads | I2C ACK |
| `WAITPIN` | pin, level | **sync, then** stall until a pin reaches a level | I2C clock stretching |

**Three corrections from `i2c-test.md`:** `BRPIN`/`WAITPIN` drain the edge queue before
reading (running ahead and reacting are contradictory); there are **two** loop counters, not
one (a multi-byte I2C transfer needs an outer loop while the inner bit loop owns the first);
and a queue entry is `(delta_t, **pin**, value)` because I2C drives SDA and SCL interleaved.

The last two are different in kind from the rest: they are the first time the chip reacts to
something it did not cause. `BRPIN` changes control flow; `WAITPIN` pauses time.

**Configuration, not instructions.** These are config registers set up once, and it matters
that they did *not* become opcodes:

| config | needed by |
|---|---|
| shift direction (LSB / MSB first) | UART is LSB-first, SPI and JTAG are MSB-first |
| pin mode (push-pull / **open-drain**) | I2C — makes `SET pin,1` mean *release* |
| clock polarity CPOL, sample edge CPHA | SPI modes 0-3 |
| pin assignment (which physical pin is "sda") | everything — see the pin-budget question |

**Hardware features earned so far**

| feature | what it deletes |
|---|---|
| a `[delay]` field on every instruction | a `WAIT` after almost every instruction (10 of 20 in UART) |
| counter + decrement-and-branch in one instruction | 7 duplicated `SHIFT` lines, and a separate decrement |
| **side-set** (any instruction can also drive a pin) | the two `SET sck` instructions in SPI's loop -- halves it |
| **bidirectional `SHIFT`** (out and in on one edge) | a separate `SAMPLE` instruction; matches what the wire does |
| **open-drain as a pin mode** | dedicated `RELEASE` / `PULL-LOW` verbs |

## UART TX

### Steps

    1.  hold TX high                 (idle)
    2.  drive TX low                 (start bit)
    3.  wait one bit period
    4.  put data bit 0 on TX
    5.  wait one bit period
    6.  put data bit 1 on TX
        ... 8 data bits, LSB first ...
    20. drive TX high                (stop bit)
    21. wait one bit period

One bit period = 434 cycles at 50 MHz / 115200 baud.

### v1 — literal, 20 instructions

            LOAD  data
            SET   tx, 1          ; idle high
            SET   tx, 0          ; start bit
            WAIT  433
            SHIFT tx             ; bit 0
            WAIT  433
            SHIFT tx             ; bit 1
            WAIT  433
            ... 8 times ...
            SET   tx, 1          ; stop bit
            WAIT  433

### v2 — delay field on every instruction, 11 instructions

`WAIT` followed almost every instruction, so fold it into the instruction word.

            LOAD  data
            SET   tx, 0  [433]   ; start bit, then hold
            SHIFT tx     [433]   ; bit 0
            SHIFT tx     [433]   ; bit 1
            ... 8 times ...
            SET   tx, 1  [433]   ; stop bit

**20 -> 11.** This is PIO's delay field, re-derived. PIO spends 5 bits of every 16-bit
instruction on it, which tells you how load-bearing it is.

### v3 — loop the data bits, 6 instructions

            LOAD  data
            SETC  7                ; 8 bits to go
            SET   tx, 0  [433]     ; start bit
    loop:   SHIFT tx
            BRNZ  loop   [432]     ; decrement, branch, then hold
            SET   tx, 1  [433]     ; stop bit

**11 -> 6.**

Note the cycle accounting: `SHIFT` costs 1 and `BRNZ` costs 1, so the delay is **432**, not
433 — `1 + 1 + 432 = 434`. The delay belongs on the **last instruction of the loop body**,
and the instructions themselves have to be counted.

This hand-counting is exactly the pain a **timestamped edge queue** would remove: express
timing as data (`(delta_t, pin_state)`) instead of as a property of the instruction stream.
At 434 cycles/bit it is merely annoying; at USB's 33 cycles/bit it is fatal.

### What UART TX cannot tell us

It never reads a pin and never makes a decision. So it says nothing about:
input, tri-state, branching on external state, or clock generation.

---

## SPI

4 wires: SCK, MOSI, MISO, CS. The **master supplies the clock**, so unlike UART there is no
timing-tolerance problem at all -- clock as fast or as irregularly as you like. **MSB first.**

### The mental model

Both chips have a shift register and they are wired into a **ring**:

         master                         slave
      ┌──────────┐                 ┌──────────┐
      │  shift   │──── MOSI ──────>│  shift   │
      │ register │                 │ register │
      │          │<--- MISO -------│          │
      └────┬─────┘                 └────┬─────┘
           │                            │
           └────────── SCK -------------┘

Every clock edge, one bit leaves each register and enters the other. After 8 edges the two
bytes have **swapped**. SPI is not two transfers at once -- it is one circular shift
spanning two chips, which is why full duplex is free. (Corollary: there is no receive-only
mode. To receive you must send something, usually 0xFF, because the clock is what moves
data.)

### Steps

    1.  drive CS low                    (select)
    2.  put the next bit on MOSI        (MSB first)
    3.  drive SCK high                  <- slave samples MOSI; we sample MISO
    4.  drive SCK low
        ... repeat 2-4, eight times ...
    5.  drive CS high                   (deselect)

Step 3 does two jobs on one edge. That is full duplex.

### v1 — literal, 4 instructions per bit

            SET   cs, 0
            SETC  7
    loop:   SHIFT  mosi          ; bit onto MOSI
            SET    sck, 1        ; rising edge
            SAMPLE miso          ; read their bit
            SET    sck, 0        ; falling edge
            BRNZ   loop
            SET   cs, 1

Budget check: SPI at 10 MHz is 5 cycles/bit, so 4 fits -- barely. At 1 MHz it is trivial.
But **two of the four instructions are just toggling SCK.** Half the budget on a clock.

### v2 — side-set, 3 then 2 instructions per bit

Let an instruction drive a pin as a *side effect* of whatever else it does:

    loop:   SHIFT  mosi  {sck=0}   ; set up MOSI while SCK is low
            SAMPLE miso  {sck=1}   ; raise SCK and sample together
            BRNZ   loop

and push the side-effect onto the branch as well:

    loop:   SAMPLE miso  {sck=1}   ; raise SCK, sample MISO
            BRNZ   loop  {sck=0}   ; lower SCK, advance the shifter

**4 -> 2 per bit.** This is PIO's side-set, re-derived, and what it deleted is visible:
the two `SET sck` instructions.

### The setup-time subtlety (open question)

In the 2-instruction version, the side-effect and the main effect land on the **same clock
edge**, so MOSI changes at the instant SCK rises -- which violates the slave's setup time.
The 3-instruction version is safe because MOSI is set up a cycle early.

Way out: **wire MOSI continuously to the shift register's top bit**, so no instruction is
needed to put a bit on the pin -- it is always there, and the instruction merely advances the
shifter. Then 2 per bit is legal. This is a real architectural decision and the kind that
bites after fabrication.

### What SPI contributed

- `SHIFT` becomes **bidirectional** -- out and in on the same edge, because that is one
  physical action, not two
- **side-set** as an instruction field
- config: MSB-first, CPOL, CPHA
- **no new pin capability**: SCK/MOSI/CS are outputs, MISO an input. SPI needs no tri-state,
  so it does not have to live on the `uio` pins.

---

## I2C

2 wires (SDA, SCL), **open-drain with external pull-ups**, so a device may only pull low or
release. The hardest of the three to express, and the easiest to fit (500 cycles/bit at
100 kHz).

### It is a party line

                  VDD
                   │
                  [R]  [R]        <- the two pull-up resistors
                   │    │
        ───────────┴────┼────────────────────  SDA
        ────────────────┴────────────────────  SCL
             │  │        │  │        │  │
          ┌──┴──┴──┐  ┌──┴──┴──┐  ┌──┴──┴──┐
          │ master │  │ sensor │  │ EEPROM │
          │ (us)   │  │  0x48  │  │  0x50  │
          └────────┘  └────────┘  └────────┘

**Everyone hears everything**; no wire goes to just one device.

    SPI:  select by WIRE     -> 4 wires + 1 CS per device
    I2C:  select by MESSAGE  -> 2 wires, forever

Devices are chosen by a broadcast **7-bit address**; the one that matches responds and the
rest stay silent until STOP.

### Steps — a full write

         ; START
     1.  release SDA and SCL          (both float high via the pull-ups)
     2.  pull SDA low                 <- START: SDA falls while SCL is HIGH
     3.  pull SCL low

         ; 7 address bits + 1 read/write bit
     4.  put the next bit on SDA      (while SCL is low)
     5.  release SCL
     6.  check SCL actually went high <- clock stretching
     7.  pull SCL low
         ... repeat 4-7, eight times ...

         ; ACK
     8.  release SDA                  (hand the wire to the slave)
     9.  release SCL
    10.  read SDA                     <- LOW = ACK, HIGH = nobody there
    11.  if high, abort
    12.  pull SCL low

         ; 8 data bits, then ACK again -- same as 4-12

         ; STOP
    13.  pull SDA low
    14.  release SCL
    15.  release SDA                  <- STOP: SDA rises while SCL is HIGH

### Two surprises that saved hardware

**Open-drain needs no new verb.** Configure the pin as open-drain and the existing `SET`
already means the right thing:

    SET sda, 0  ->  drive low  (uio_out=0, uio_oe=1)
    SET sda, 1  ->  release    (uio_oe=0, the pull-up takes it high)

**START and STOP need no special hardware.** They are ordinary `SET` sequences in a
particular order. I2C's "illegal" framing transitions are just careful pin writes.

### What is genuinely new: reacting to the outside world

| step | need | verb |
|---|---|---|
| read SDA, low = ACK | branch on what a pin reads | **`BRPIN`** pin, level, target |
| check SCL really went high | stall until a pin reaches a level | **`WAITPIN`** pin, level |

**ACK** is the addressed device raising its hand. The master releases SDA and gives it one
clock:

    device present  ->  it pulls SDA LOW   ->  we read 0  -> "I am here"
    nobody home     ->  nobody pulls       ->  pull-up holds HIGH
                                           ->  we read 1  -> "no such device"

`BRPIN sda, 1, nack` asks *"did anybody answer?"* — which is also exactly how an I2C
**bus scanner** works: try all 128 addresses and see which ACK. Good
reverse-engineering firmware, and free once `BRPIN` exists.

**Clock stretching** is the slave's only way to say "wait" — there is no wire for it, so it
just holds SCL down. Open-drain means the slave pulling low beats us releasing.
`WAITPIN scl, 1` asks *"has the slave let go of the clock yet?"* Skip it and you clock out
the next bit while the slave is not looking.

### The program — 5 instructions per bit

            ; ---- START ----
            SET   sda, 1
            SET   scl, 1
            SET   sda, 0   [t]        ; START
            SET   scl, 0   [t]

            ; ---- 8 bits ----
            LOAD  data
            SETC  7
    bit:    SHIFT sda                 ; bit onto SDA, SCL low
            SET   scl, 1              ; release clock
            WAITPIN scl, 1            ; clock stretching
            SET   scl, 0   [t]
            BRNZ  bit

            ; ---- ACK ----
            SET   sda, 1              ; release, let the slave answer
            SET   scl, 1
            WAITPIN scl, 1
            BRPIN sda, 1, nack        ; HIGH = NACK = abort
            SET   scl, 0   [t]

            ; ---- STOP ----
            SET   sda, 0
            SET   scl, 1
            WAITPIN scl, 1
            SET   sda, 1   [t]        ; STOP

Side-set trims the two `SET scl` lines, taking the loop to ~3 per bit. Against 500 cycles/bit
this is nothing.

### Why I2C should drive the design

UART and SPI are **pure output schedules** -- the chip decides everything and the timing is
known in advance. I2C is the first protocol where the outside world talks back and the
program must react.

**Any architecture that can release a wire, look at what somebody else did to it, and branch
on the result can trivially do UART and SPI. Build it the other way round and the chip will
be able to talk but not listen.**

---

## JTAG, PS/2, SWD — one new thing between them

Cheap paper pass. Verdict: **no new verbs.** One new *hardware* feature: parity.

### JTAG — adds nothing
TCK, TMS, TDI, TDO. Master clocks it, like SPI.

        SET   tms, <value>        ; steer the TAP state machine
        SHIFT tdi                 ; data out, TDO in (bidirectional SHIFT)
        SET   tck, 1 / 0          ; or side-set
        BRNZ  loop

The "TAP state machine" is **firmware** -- a sequence of TMS values shifted out. JTAG is SPI
with a second control pin. This is why it is the right Phase 8 demo: add a protocol with the
architecture frozen, ~1 day.

### PS/2 — the device supplies the clock
2 wires, but the **device** clocks, so the chip is a *follower*:

        WAITPIN clk, 0            ; wait for the device's falling edge
        SHIFT   data              ; sample on it

`WAITPIN`, built for I2C clock stretching, covers it unchanged. Frame is 11 bits:
start, 8 data, **odd parity**, stop.

### SWD — turnaround plus parity
SWCLK plus bidirectional SWDIO. Needs turnaround (have it), reading the 3-bit ACK
(`BRPIN`, have it), and **parity** on both the request and data phases.

### The finding: parity, and it is not a verb

Parity is "XOR of every bit that went past" -- a one-bit accumulator on the shift path:

        ┌──────────────┐
    ───>│  shift reg   │───> pin
        └──────┬───────┘
               │ every shifted bit
               v
        ┌──────────────┐
        │ parity ^= bit│      1 flip-flop + 1 XOR gate
        └──────────────┘

**Why this matters more than parity itself.** It is the cheapest member of exactly the family
USB and CAN need:

| transform | mechanism | cost |
|---|---|---|
| parity | XOR accumulator over shifted bits | 1 flop |
| NRZI | transform each bit from the previous one | 1 flop |
| bit stuffing | count consecutive identical bits, insert | ~3 flops + compare |
| CRC5/15/16/32 | shift register with XOR taps | 5-32 flops |

All of them are **accumulators on the shift path**: same place, same shape, different width.

**Architectural conclusion:** do not design the shifter as "a register that shifts". Design it
as a **shift path with a pluggable transform stage**. Parity is the first, nearly-free
instance; NRZI, stuffing and CRC drop into the same socket. That is the "layers bolt on"
property, made concrete.

---

## USB low-speed (1.5 Mbps) — the protocol that shapes the design

33 cycles/bit at 50 MHz. This is the tight one.

### What it needs

| requirement | notes |
|---|---|
| differential pair D+/D- | **not** simply complementary -- `SE0` (end of packet) drives *both* low, so the two pins need independent control |
| NRZI encoding | a 0 causes a transition, a 1 causes none |
| **bit stuffing** | after 6 consecutive 1s, insert a 0 to force a transition for clock recovery |
| SYNC pattern | `00000001` opens every packet |
| EOP detection | `SE0` for 2 bit times, then J for 1 |
| CRC5 / CRC16 | tokens and data respectively |
| turnaround | host and device share the pair |

### The structural problem: bit stuffing breaks fixed loop counts

Every other protocol so far sends a **known** number of bits, so `SETC 7` + `BRNZ` works.
With stuffing, a byte takes **8 or 9 bit times** depending on its contents.

So a fixed loop count cannot express USB. Either
- the firmware checks after every bit whether a stuff is due and conditionally inserts one --
  several instructions inside a 33-cycle budget that already has NRZI and a CRC to fund, or
- **the hardware does it transparently** and the loop stays a plain 8-bit loop.

That is the decisive argument for putting stuffing in hardware. Same for NRZI and CRC:
as separate instructions they do not fit in 33 cycles; as *side effects of `SHIFT`* they are
free.

**This is what replaces PIO's ARM core.** PIO can bit-bang NRZI and stuffing only because a
Cortex-M0+ next door computes the CRC. PE-Chip has nobody, so the shift path must.

---

## CAN — the one requirement nothing else has

### What it needs

| requirement | notes |
|---|---|
| dominant / recessive signalling | dominant = drive low, recessive = release. **Exactly open-drain semantics** -- already have it |
| bit stuffing | after **5** consecutive identical bits, insert one of opposite polarity |
| CRC15 | another polynomial in the same socket |
| **arbitration** | see below |

### Arbitration: read-while-write with a mid-bit abort

While sending its identifier, every node monitors the bus. If a node transmits **recessive
(1)** but reads back **dominant (0)**, a higher-priority node is talking: it has lost
arbitration and must stop transmitting *immediately* and become a receiver.

So: compare what was read against what was just written, every bit, and abort on mismatch.
Nothing else in the set needs this. Neither PIO nor most bit-bang designs do it cleanly.

### Proposed answer: expose the mismatch as a pseudo-pin

Rather than a new verb, have the hardware compare read-back against transmitted and expose
the result as a **readable pseudo-pin**. Then the existing verb covers it:

        BRPIN mismatch, 1, lost_arbitration

Same trick generalises: the encoding layer's status (a stuff bit was inserted, the CRC so
far) can be surfaced as pseudo-pins or as shift-register sources, so `BRPIN` and `SHIFT`
reach them without new opcodes.

---

## Verb list after seven protocols

    SET   SHIFT   LOAD   SETC   BRNZ   BRPIN   WAITPIN

**Still seven.** UART, SPI, I2C, JTAG, PS/2, SWD, and (given hardware transforms) USB and CAN.
Nothing since I2C has added a verb -- strong evidence these seven are the real core, and that
the differentiation belongs in the **shift-path transforms** and the **config**, not in more
opcodes.

Ethernet 10M remains out of scope: 5 cycles/bit needs an autonomous streaming mode with no
instruction fetch in the loop, which is a different execution model rather than another
transform.

---

## Open questions raised so far

1. **Where does `LOAD` get its byte from?** A FIFO fed over the host pins? `ui_in` directly?
   Decides whether a FIFO is needed and how the host interface works.
2. **Is `WAIT` still needed** now every instruction has a delay field? Only for waits longer
   than the field can encode. 434 needs 9 bits. PIO's field is 5 bits (max 31) and leans on
   a clock divider instead.
3. **Delay field width.** 9 bits covers 434 directly; a clock divider lets the field be much
   smaller. Which is cheaper? Note SPI's timing comes from a clock *we generate*, not a rate
   we must match -- so a divider serves SPI and I2C well and only UART really needs 434.
4. **One counter or several?** UART and SPI need one. Nested loops would need two.
5. **MOSI driven by an instruction, or wired continuously to the shifter's top bit?**
   Decides whether SPI's 2-instructions-per-bit version is legal (setup time).
6. **How is a pin named in an instruction, and how many bits does that cost?**
   The sharpest question, because it sets the instruction width.

   | scheme | pins nameable | bits | cost |
   |---|---|---|---|
   | `uio` only | 8 | 3 | UART and SPI must share those 8 with I2C |
   | all pins | 24 | 5 | 2 fewer bits for everything else |
   | middle | 16 | 4 | 1 fewer bit; must choose which 16 |
   | config register (PIO's answer) | any | ~0 | a setup step, less freedom mid-program |

   In a 16-bit instruction this is decisive:

       [ opcode 4 ][ pin 3 ][ delay 9 ]   delay max 511  -> 434 fits
       [ opcode 4 ][ pin 5 ][ delay 7 ]   delay max 127  -> 434 does NOT fit

   **The programs argue for the config-register approach**: UART touches 1 distinct pin,
   I2C 2, SPI 4. Never more than four. Encoding a full 24-pin address into every instruction
   buys flexibility no program uses.

## Pin budget

    ui_in  [7:0]   8   input only
    uo_out [7:0]   8   output only
    uio    [7:0]   8   bidirectional -- the ONLY ones that can tri-state
                  ----
                  24   (clk, rst_n and ena are separate)

Only the **turnaround** protocols need `uio`:

| protocol | pins | needs tri-state? |
|---|---|---|
| UART | TX (out), RX (in) | no |
| SPI | SCK, MOSI, CS (out), MISO (in) | no |
| JTAG | TCK, TMS, TDI (out), TDO (in) | no |
| I2C | SDA, SCL | **yes** |
| SWD | SWCLK (out), SWDIO (bidir) | **yes** |
| USB | D+, D- | **yes** |
| CAN | TX, RX | yes-ish |

So a workable allocation, with the host interface costing 3 inputs + 1 output:

    uio[7:0]     8   I2C, SWD, USB, CAN -- reserved for anything that turns around
    uo_out[7:0]  8   UART TX, SPI SCK/MOSI/CS, JTAG TCK/TMS/TDI, debug/trace
    ui_in[7:0]   8   UART RX, SPI MISO, JTAG TDO, + host SCK/MOSI/CS

Leaving ~5 inputs and ~7 outputs spare, with all 8 `uio` free for protocols. Comfortable,
not tight -- the earlier assumption that `uio` was the whole protocol port was too
pessimistic.
