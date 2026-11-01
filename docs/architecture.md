# PE-Chip architecture

> **FROZEN 31 Oct 2026.** The ISA and block set are locked after five iterations (eleven
> protocol roles, seven verbs, zero additions) and a scouting pass over the ~25-entrant field.
> Changes from here must pay for themselves against a solo schedule with ~11 weeks to the
> deadline. Extension *hooks* may be reserved (see S11); new *features* need a reason the
> current set cannot meet. The build spine comes next, not a sixth iteration.

The design, as it stands. Every decision here is traceable to a protocol requirement or a
measured number -- see `verbs.md` for the derivation and `i2c-test.md` for the validation
that produced the sync rule and the second counter.

**Target:** 6x4 tiles = 916,214 um2 die -> ~550,000 um2 usable. 50 MHz default. The organizer
has steered entrants to 6x4 and left 8x4 unconfirmed, so **6x4 is the budget, not a fallback.**

---

## 1. The core idea: timing is data, not control flow

PIO and every bit-bang design express timing as **waits between instructions**:

    SHIFT tx  [433]     "do this, then idle 433 cycles"
    BRNZ loop [432]     and you hand-count 1 + 1 + 432 = 434

Two consequences: the programmer counts cycles by hand *including the cost of the
instructions themselves*, and fast protocols become impossible because there is no room to
run the instructions that would schedule a short bit.

PE-Chip expresses timing as **appointments**:

    (delta_t, pin, value)     "this long after the last edge, make this pin do this"

The sequencer writes appointments into a queue; a free-running time base plays them out at
exactly those instants.

    sequencer:   ..thinking.. ..thinking..        (whenever, at any speed)
    queue:       [dt,pin,val][dt,pin,val][...]
    pins:        ────────────┐           ┌────    (exact, always)
                             └───────────┘

**What this buys**

1. **Fast protocols work.** Five instructions computing a 2-cycle bit is fine, because the
   instructions ran *earlier*.
2. **No hand-counting.** You say 434 and you get 434, regardless of how many instructions
   ran in between. Add an instruction to a loop and nothing breaks.
3. **Timing becomes provable.** Prove once that an edge scheduled at T emerges at T, and no
   program can violate timing. Under PIO, correct timing is a property of every individual
   program and must be re-argued each time.

**Why nobody has done this in a chip this small.** The technique is standard in bench
pattern generators and ATE. It needs a queue plus a program big enough to keep it fed: a
16-entry appointment queue is cheap in flip-flops, but the ~200-instruction programs that drive
it are not -- at 49 um2/bit in flops, program memory is unaffordable; at ~4.9 um2/bit in SRAM it
is not. PIO also had an ARM core next door to keep it fed, so it never needed the autonomy.

### Lineage, and the one property that ties the design together

This is not a new trick so much as a **known-good architecture assembled at a scale nobody has
tried in open silicon** -- and naming its lineage is part of the pitch:

- **Spine: time-decoupled Access/Execute** (Smith, ISCA 1982). The sequencer is "execute", the
  time base delivers edges to the pins in time, and the queue is the decoupling buffer. We
  decouple computation from **physical time** rather than from memory latency.
- **Execution model: a hardware discrete-event scheduler** -- a delta-list / future-event queue.
  "Fire when the time-tag arrives" is discrete-event-simulation semantics, *not* dataflow (there
  is no token-matching store, so the dataflow label would not survive review).
- **Instruction word: horizontal microcode** (orthogonal fields issued together), not VLIW --
  there is no scheduling compiler or parallel function units.
- **Reprogrammability narrative: transport-triggered** -- adding a protocol re-routes transports
  (which transform stages a value passes through), it does not add opcodes.
- **Transform pipeline: a 1-D reconfigurable systolic chain** (not a general CGRA).
- **Prior art we situate against: ATE "sequencer-per-pin"** pattern generators. Our novelty is
  doing it **autonomously, on 6x4, with an open toolchain** -- plus capture-as-receiver.

**The one property that is simultaneously the novelty, the lineage, and the proof:**

> The queue is never empty when the time base reaches a due appointment.

As architecture that is Decoupled Access/Execute's *no loss of decoupling*; as a scheduler it is a
*queue-occupancy* property. **What is actually proven today** (see `methodology.md`/`evidence.md`):
(1) an **occupancy bound on the RTL** (`0 ≤ occ ≤ DEPTH`, by k-induction — no overflow/underflow);
(2) the schedulability condition (instr/bit ≤ cyc/bit) is tight *in a model*; and (3) the
**timely-delivery theorem at the model level** (`formal/timely_z3.py`, z3) — under explicit
assumptions **A1** (fire-times strictly increasing) and **A2** (every appointment enqueued by its
fire-time, the runway condition), the time base fires each appointment exactly at its deadline,
connecting required events → deadlines → pin actions. **What remains** (and must not be claimed as
done): discharging **A2 on the RTL** — proving the sequencer meets the issue-rate under the
throughput condition and tying it to the PIFO, so timely delivery holds on the hardware, not just the
model. That RTL discharge is the clear next verification goal; an occupancy bound alone does not give
it (an always-empty queue satisfies the bound).

**Positioning note.** Half the field (incl. a competitor literally named "SRAM-Programmed
Protocol Emulator") puts a program in SRAM. We never lead with that -- it is an implementation
detail. We lead with the decoupled time base, the appointments, provable timing, and
capture-as-receiver.

---

## 2. Block diagram

     ┌────────────────────────────────────────────────────────┐
     │ 1. PROGRAM MEMORY      2 KB SRAM = 512 instructions    │
     └───────────────────┬────────────────────────────────────┘
                         │ fetch
     ┌───────────────────▼────────────────────────────────────┐
     │ 2. SEQUENCER                                           │
     │    PC · decoder · shift register · 2 loop counters     │
     └──────┬──────────────────────────────┬──────────────────┘
            │ bits                         │ appointments
     ┌──────▼──────────────────┐  ┌────────▼─────────────────┐
     │ 3. SHIFT PATH           │  │ 4. TIME BASE             │
     │    byte <-> bits        │  │    one free-running      │
     │    + transform socket   │  │    counter               │
     └──────┬──────────────────┘  └────────┬─────────────────┘
            │                              │
            └─────────────────────►┌───────▼─────────────────┐
                                   │ 5. TIMED I/O            │
                                   │    edge queue    (out)  │
                                   │    capture FIFO  (in)   │
                                   └────────┬────────────────┘
                                            │
                                   ┌────────▼────────────────┐
                                   │ 6. PIN UNIT             │
                                   │    drive / release/read │
                                   └────────┬────────────────┘
                                            │  24 pins
     ┌──────────────────────────────────────────────────────┐
     │ 7. HOST PORT    load programs, stream data            │
     └──────────────────────────────────────────────────────┘

---

## 3. The instruction set — seven verbs

Derived from UART, SPI and I2C; confirmed against JTAG, SWD, PS/2, USB and CAN without
addition. See `verbs.md`.

| verb | operands | meaning |
|---|---|---|
| `SET` | pin \| **cfg**, **value ∈ {0,1,Z}**, [delay] | queue an appointment (pin), or **write a config register** (cfg) |
| `SHIFT` | pin, [delay] | one bit out of the shift register onto a pin, one bit in from a pin |
| `LOAD` | **source** | fill the shift register from: TX FIFO, immediate, **CRC register**, capture FIFO, or itself |
| `SETC` | counter, n | load a loop counter |
| `BRNZ` | counter, target, [delay] | decrement, branch if not zero |
| `BRPIN` | pin, level, target | **sync**, then branch on what the pin reads |
| `WAITPIN` | pin, level | **sync**, then stall until the pin reaches a level |

Configuration lives in registers, not opcodes: shift direction (LSB/MSB), pin mode
(push-pull / open-drain), SPI CPOL and CPHA, pin assignment, transform select, and the
**compare register**.

**`SET` reaches both address spaces** *(iteration 2)*, selected by one flag bit:

    SET pin, value [delay]   ->  queue an appointment
    SET cfg, value           ->  write a config register, immediately

The `pin` field names one of 16 config registers; the 16-bit field carries the value. Still
one verb, two address spaces -- and it closes a previously vague point, since config was
always assumed but had no stated way to be written.

### Pseudo-pins

Hardware status is exposed as **readable pseudo-pins**, so `BRPIN` reaches it without new
opcodes:

| pseudo-pin | reads 1 when | needed by |
|---|---|---|
| `match` | the shift register equals the compare register | **I2C slave** address match |
| `mismatch` | what was read back differs from what was driven | **CAN** arbitration |
| `queue_empty` | the edge queue has drained | flow control |

This is the general escape hatch: new hardware status becomes a pseudo-pin rather than a
new instruction.

---

## 4. Instruction encoding — 32 bits

The SRAM is natively 32 bits wide, so one instruction is one word and no packing logic is
needed.

     31        28 27     24 23         16 15                    0
    ┌────────────┬─────────┬─────────────┬───────────────────────┐
    │   opcode   │   pin   │    flags    │   delay  or  number   │
    │   4 bits   │ 4 bits  │   8 bits    │        16 bits        │
    └────────────┴─────────┴─────────────┴───────────────────────┘

- **opcode** 4 bits: 7 verbs used, 9 spare
- **pin** 4 bits: 16 nameable pins. Programs touch at most 4 distinct pins (UART 1, I2C 2,
  SPI 4), so this is generous rather than tight
- **flags** 8 bits: value for `SET`, level for `BRPIN`/`WAITPIN`, counter select, side-set.
  Deliberately roomy -- running out of encoding space in month three is expensive
- **delay / number** 16 bits: up to 65,535 cycles (1.3 ms at 50 MHz); also holds branch
  targets (512 instructions needs 9 bits) and loop counts

Worked example:

    0x130001B2
      │ │ │ └──── 0x01B2 = 434    hold 434 cycles
      │ │ └────── 0 = low         drive it low
      │ └──────── 3               pin 3
      └────────── 1 = SET
    = "drive pin 3 low, hold for 434 cycles"

**Capacity:** 2 KB / 4 bytes = 512 instructions. All protocols together are ~200.

---

## 5. The timed I/O block

### Queue entry

    (trigger, pin, value, sample_pin)

    trigger =  after Δt              a time      -- master protocols
            |  on edge of pin P      an event    -- slave protocols
            |  on edge of P, or Δt   whichever comes first (timeout)

Plus a **`chain`** bit *(iteration 5)*: *"fire together with the next entry."* The playout
hardware pops entries while `chain` is set and applies them all on one clock edge. Without
it, two appointments due at the same instant fire a cycle apart -- harmless for I2C (0.2% of
a bit) but **fatal for Ethernet (50%)** and wrong in principle for a differential pair like
USB's `SE0`, where skew is exactly what must not happen. One bit per entry.

### What Δt is measured from

*(Iteration 5.)* If this is undefined, two programs with identical instructions produce
different waveforms depending on how far the sequencer ran ahead -- which would destroy the
determinism claim entirely.

    now                     the time the last appointment fired
    next_fire = now + Δt    and firing sets now = next_fire

**Δt is always relative to the previous edge**, never to when the instruction executed. That
is what makes the program's distance ahead irrelevant. `now` is reset in two cases: after a
`SYNC` (implicit in `BRPIN`/`WAITPIN`) it becomes the current time base, and on an
edge-triggered appointment it becomes the instant the edge arrived -- so a slave protocol's
timing is automatically relative to the *master's* edges.

**The trigger is polymorphic** *(iteration 2)*. A clock-follower does not generate timing,
it reacts to someone else's edges, so forcing it through `WAITPIN` was the wrong tool. One
queue serves both: master protocols are time-triggered, slave protocols edge-triggered.

**Edge-trigger ordering semantics** *(from an external review; previously undefined)*. An
edge-triggered appointment has no fire-time until its edge arrives, so it does **not** sit in the
time-ordered PIFO. It lives in a small **armed set** watched by per-pin edge detectors, with these
rules:
- **No head-of-line blocking.** A timed appointment that becomes due fires regardless of any
  waiting edge-triggered entry. The armed set and the PIFO are independent structures; a waiting
  edge entry gates only *its own* firing, never the queue.
- **Missed edges.** An armed entry captures only edges *after* it is armed; a one-deep
  pending-edge latch per watched pin catches a single edge arriving in the arming cycle, so a
  one-cycle race does not lose it. Edges before arming are, by definition, not for this entry.
- **Simultaneity.** If an edge arrives the same cycle a timed appointment is due, the input
  **sample** is ordered before the timed **drive**; two actions that must land on the same clock
  edge use the `chain` bit, with the delta-cycle insertion-order tiebreak (S5 PIFO).

This is what makes **SPI slave, I2C slave, JTAG slave and PS/2 work at full speed** -- the
program queues edge-triggered appointments *in advance* and is not in the loop at all.
Before this change the chip could only ever be the master.

- `pin` is **required**: I2C drives SDA and SCL interleaved, so bare `(delta_t, value)`
  pairs cannot express it. *(Finding from `i2c-test.md`.)*
- `sample_pin` is **required**: at the appointed instant the hardware drives `pin` to
  `value` **and**, if set, latches `sample_pin` into the shift register. SPI needs this --
  MISO must be sampled on the SCK rising edge, which is an exact instant that arrives long
  after the instruction executed. *(Finding from `spi-test.md`.)*

One appointment, both actions -- but **not necessarily the same instant** *(refinement from an
external review; corrects an earlier "same instant" claim)*. The drive (clock *launch*) and the
sample are one *logical* event, but the sample must fire at an **offset**: the external device
presents valid data only `t_valid` after the launching edge, and our input path adds a 2-FF
**synchroniser** latency. So a sampled appointment carries a **`sample_offset`**, and the hardware
distinguishes three times:

    launch        tr                 the SCK edge we drive
    device-valid  tr + t_valid       when the device's MISO is settled
    sample        tr + sample_offset  offset >= t_valid + sync_latency

Sampling at the launch edge (`offset = 0`) is an off-by-one bug. **Verified in `test/sampling`**:
with `t_valid = 5`, `sync = 2`, `offset = 0` decodes `0x5A` (wrong), `offset >= 7` decodes `0xB4`
(correct).

**Both halves are optional.** *(Finding from `uart-test.md`.)*

| drives | samples | example |
|---|---|---|
| yes | no | UART TX, I2C SCL |
| no | yes | **UART RX** (receive-only: no pin driven) |
| yes | yes | SPI -- drive SCK, sample MISO on the same edge |

### Depth

The queue is a **runway, not storage**. It does not grow with program size -- that is what
the 2 KB program memory is for. Depth only decides how long the sequencer may be away:

    depth x time-per-appointment = runway

    16 slots x 434 cycles = 6,944 cycles   (UART: vast)
    16 slots x   5 cycles =    80 cycles   (Ethernet: tight)

So depth matters for *fast* protocols, not big programs. ~16 entries is the working
assumption; see open questions.

### The queue is a priority scheduler (PIFO), not a plain FIFO

*(Decision 31 Oct 2026.)* Relative `delta_t` appointments emitted in program order are already
time-sorted, so a FIFO is *sufficient*. We go one step further: the **enqueue path accumulates
delta into an absolute fire-time**, and the queue is a small **PIFO** (push-in first-out priority
queue) keyed on that fire-time -- the networking-dataplane primitive (Sivaraman et al.,
SIGCOMM'16), imported at N=16.

- **The ISA does not change.** The sequencer still thinks in `delta_t`; only the queue
  microarchitecture changes. `now` and the `delta_t` semantics of this section are unaffected.
- **What it buys:** out-of-order insertion and **merging multiple independent pin timelines into
  one exact time-ordered stream** -- multi-channel scheduling a FIFO cannot express. This is the
  strongest novelty-per-gate in the design, and the reason the design is a *scheduler*, not a
  bit-banger with a delay field.
- **Cost:** the queue is already flip-flops (S10a), so the only delta over a FIFO is a comparator
  + mux per cell (~3-5k um2, <1%). At N=16 a register-array priority queue is exhaustively /
  BMC-verifiable -- a *verification asset*, not a liability.
- **Fallback:** if RTL cost or the proof surprises us, the plain FIFO is the documented,
  provably-sufficient fallback -- no ISA or programming-model change to retreat to.
- **Coincident appointments** (equal fire-time) break ties by insertion order -- discrete-event /
  Verilog delta-cycle semantics, the citeable precedent. The `chain` bit still forces "same clock
  edge" where true simultaneity is required. **Counter wrap** uses a modular/epoch compare.

### Pattern loop / replay

*(Decision 31 Oct 2026, from step-sequencer prior art.)* A periodic waveform -- a bus clock, PWM,
a refresh strobe -- replays from the queue under a loop counter + base pointer (reusing a loop
counter, S7) rather than being re-queued edge by edge. Cheap, and it widens the protocol set
toward anything with a repeating line pattern.

### Capture is the same block backwards

    OUT:  sequencer -> queue -> [time base] -> pin
    IN:   pin -> [time base] -> capture FIFO -> sequencer

One time base serves both. Because a recorded edge has the same shape as a scheduled one,
**the capture FIFO's output is already in the format the edge queue consumes**:

    capture FIFO ──────────► edge queue
      (what happened)         (what to do)

That single arrow is: logic analyser, protocol auto-discovery, and **capture -> edit ->
replay**. This is the "protocol workbench" claim, and it is one mechanism, not four
features bolted together.

### The capture FIFO is also the receiver

*(Finding from `uart-test.md`.)* A full-duplex UART transmits and receives at once. There
is one sequencer: TX is a schedule the chip controls, RX begins at an instant it cannot
predict, and a single program cannot both play out a TX schedule and sit in `WAITPIN`.

**PIO spends a second state machine on this** -- their datasheet says so directly: *"using
multiple state machines to run different parts of the same interface, e.g. TX and RX side
of a UART."* That is duplicated registers, a second program, real area.

PE-Chip does not need one. The capture FIFO timestamps every edge autonomously, with no
instruction executing:

    RX pin ──► capture FIFO ──► [ t=0 fell, t=434 rose, t=1302 fell, ... ]

The sequencer stays busy transmitting; afterwards it reads the timestamps and reconstructs
the byte by dividing each interval by the bit period. **This is a direct area win over PIO,
from a block already being built for the logic-analyser feature.**

It is also more accurate: a polled `WAITPIN` locates the start edge to within one cycle
(1 in 434, ~0.23%, accumulating over ten bit periods), while a capture timestamp records it
exactly, so every bit centre is computed from a precise origin.

**This generalises.** PS/2 RX arrives at the same answer independently
*(`other-protocols-test.md`)*: let the FIFO timestamp the edges and reconstruct afterwards,
rather than stalling per bit. Two protocols pointing at the same conclusion makes it a rule
rather than a UART trick --

> **Receive belongs on the capture path, not the instruction path.**

### Trigger and circular buffer

*(Iteration 5.)* A logic analyser rarely wants "stop when full" -- it wants the events
*around* an interesting moment, including what came before it:

    capture mode:  circular -- overwrite oldest, keep running
    trigger:       a condition that freezes the buffer
    result:        pre-trigger AND post-trigger events

The trigger reuses machinery that already exists for other reasons: the edge detector, the
`WAITPIN` comparator, the `match` pseudo-pin, or a host command. Cost ~200 um2 -- a mode
bit, a trigger-select register and a freeze flag.

This is the difference between "we have a capture FIFO" and "we have a logic analyser".

Cost: reconstruction needs interval/bit-period arithmetic -- firmware is fine at 434 cycles
per bit, but it is a real input to the open ALU question (S11.7).

---

## 6. The sync rule

**`BRPIN` and `WAITPIN` drain the edge queue before reading a pin.**

*(Finding from `i2c-test.md`.)* Running ahead and reacting to input are contradictory: if
the queue holds pending appointments, the program is at time T+n while the pins are still
at time T, and "what does SDA read right now" is meaningless.

**Invariant -- the drain stops at the dependency** *(from an external review)*. The sync does a
**full** drain (to `occ = 0`), and the compiler guarantees that is safe by never scheduling,
*ahead* of a `BRPIN`/`WAITPIN`, any edge whose value or timing depends on that read. A data
dependency is a **barrier**: everything queued before the sync is unconditional, so draining it
cannot execute a dependent action prematurely. Equivalently -- the sync drains to empty, the pins
reach the program's `now`, and only then is the read taken; **partial drains are not permitted**.
This is both a checkable hardware property (`occ = 0` at every sync point) and a compiler
obligation (no value read after a sync feeds an edge scheduled before it).

It is not fatal because the two needs belong to different protocols:

| | wants to run ahead | must react |
|---|---|---|
| Ethernet (2 cyc/bit) | **essential** | no |
| USB (33) | **yes** | barely |
| SPI (50) | helpful | no |
| UART (434) | no | no (TX) |
| **I2C (500)** | **no** | **constantly** |

The protocols that must react are slow and do not need the runway. The protocols that need
the runway are pure output schedules and never execute these instructions. So the sync
costs nothing in either case.

### Clock-follower protocols are fully synchronous

*(Finding from `other-protocols-test.md`.)* A protocol that waits on an **external** clock
every bit hits a sync point every bit, so it never runs ahead at all:

| the chip... | queue helps? | examples |
|---|---|---|
| generates the timing | **yes** | UART TX, SPI master, I2C, USB, Ethernet |
| follows an external clock | **no -- syncs every bit** | PS/2, SPI *slave*, JTAG slave |

Every clock-follower in the target set is slow (PS/2 is ~3,000 cycles/bit), so the two never
conflict. But **a fast clock-follower would be a genuine limit of this architecture**, and
that is worth stating rather than discovering later.

    BRPIN / WAITPIN:
      1. wait until the edge queue is empty
      2. the pins are now at the program's "now"
      3. read the pin and act

### Two kinds of input

*(Finding from `spi-test.md`.)* There are two, and they are not interchangeable:

| | when it happens | used by |
|---|---|---|
| **synchronous read** | at instruction time, after draining the queue | I2C ACK, clock stretching |
| **scheduled sample** | at appointment time, as the edge plays out | SPI MISO, any fast protocol |

`BRPIN`/`WAITPIN` are the first kind. The `sample_pin` field of a queue entry is the second.
A design with only one kind cannot do both I2C and fast SPI.

---

## 6a. The sustained throughput rule

*(Finding from `spi-test.md`.)* The queue buys **burst tolerance, not free throughput**.

    instructions-per-bit  must be <=  cycles-per-bit

**Fetch is two-phase** *(implemented; verified against a registered SRAM)*. The IHP SRAM has a
1-cycle *registered* output, so the sequencer runs **phase 0 = present PC / phase 1 = decode+execute
the returned word** -- i.e. **2 cycles per instruction**. This was caught by a full-chip functional
sim (`rtl/pe_soc_tb.v`): the combinational-fetch version produced `0x00` from a registered SRAM; the
two-phase version loads over SPI and emits a correct UART `0x55`. Consequence for S6a: the real
budget is **instructions-per-bit x 2 <= cycles-per-bit** -- UART/SPI/I2C still fit with margin (UART
2x2=4 << 434; SPI 10 MHz 2x2=4 < 5). A **PC+1 prefetch** (1 instr/cycle, taken-branch bubble) is the
optimization to recover the full budget if a fast protocol ever needs it. Each instruction then
costs two cycles, but timing is still data: if a bit period is 5 cycles and the loop takes 2
instructions (side-set), the program stays ahead forever. Take 6
instructions and it loses a cycle per bit: the queue drains, and once empty the wire stalls.

| protocol | cycles/bit | instructions/bit | sustainable? |
|---|---|---|---|
| I2C 100 kHz | 500 | 5 | yes, 100x over |
| UART 115200 | 434 | 2 | yes |
| SPI 1 MHz | 50 | 4 | yes |
| **SPI 10 MHz** | **5** | 4 naive / **2 with side-set** | **yes -- side-set is load-bearing here** |
| USB LS | 33 | ~4 + hardware encoding | yes, *if* NRZI/stuffing/CRC are hardware |
| Ethernet 10M | 2 (at 40 MHz) | any | **no** -- needs the streaming mode |

This is the test every future protocol must pass, and the honest statement of why Ethernet
needs a different execution model rather than another transform.

## 7. Registers

| register | width | why |
|---|---|---|
| PC | 9 bits | 512 instructions |
| shift register | 32 bits | matches the SRAM word; holds a byte with room to spare |
| loop counter A | 8 bits | the bit loop |
| **loop counter B** | 8 bits | **nested loops** -- a multi-byte I2C transfer needs an outer loop over bytes while the inner bit loop owns counter A *(finding from `i2c-test.md`)* |

At 49 um2/bit measured, the whole register file is roughly `(9+32+8+8) x 49 = 2,793 um2`,
about 0.5% of the budget. Registers are not where the area goes.

---

## 8. The shift path and its socket

The shift register converts bytes to bits and back. Between it and the pin sits a
**pipeline of bypassable transform stages** -- *not* a mux. USB needs NRZI **and**
bit-stuffing **and** CRC simultaneously, so they chain.

### TX order

    shift register ──► CRC ──► bit-stuff ──► NRZI/Manchester ──► pin
                        │          │              │
                    over RAW    insert        encode the
                     data      extra bits     line levels

Order is not arbitrary, and getting it wrong is a classic protocol bug:

- **CRC before stuffing** -- the checksum covers the *unstuffed* data; stuffed bits are a
  line-level artifact and must not enter it.
- **Stuffing before NRZI** -- stuffing exists to force transitions for clock recovery, and
  NRZI is what turns a bit into a transition.

**RX is the exact inverse:** `pin -> NRZI decode -> de-stuff -> CRC check -> shift register`.

### Per-protocol configuration

| protocol | CRC | stuff | line encoding |
|---|---|---|---|
| UART / SPI / I2C / JTAG / SWD | off | off | off |
| PS/2 | parity | off | off |
| USB LS | CRC5 / CRC16 | after 6 | NRZI |
| CAN | CRC15 | after 5 | off |
| Ethernet | CRC32 | off | Manchester |

**For the first three protocols every stage is off and bits pass straight through**, which
is why UART/SPI/I2C never had to think about this.

### Cost: ~3,000 um2

| stage | implementation | flops |
|---|---|---|
| CRC | **one configurable-polynomial shift register** -- CRC5/15/16/32 differ only in polynomial and width, both config | 32 |
| bit stuffing | run-length counter + threshold + insert control | ~4 |
| NRZI / Manchester | XOR against the previous bit or a half-bit clock | 2 |
| parity | shares the CRC register (parity is CRC-1) | 0 |

**One configurable CRC covers all four polynomials.** That is what makes the socket cheap.

### Control

One config register, three fields *(iteration 5)*:

    cfg.transform:
      [15:12]  line encoding   0=off  1=NRZI  2=Manchester
      [11: 8]  stuff threshold 0=off  5=CAN   6=USB
      [ 7: 0]  CRC select      0=off  1=parity  2=CRC5  3=CRC15  4=CRC16  5=CRC32

**Chain order is fixed**, not configurable -- every protocol in the set wants
`CRC -> stuff -> encode`, and fixing it removes a mux per stage.

### Why this replaces PIO's ARM core

PIO can bit-bang NRZI and stuffing only because a Cortex-M0+ next door computes the CRC.
PE-Chip is standalone. The arithmetic: USB low-speed gives **33 cycles per bit**, in which
the design must drive the pin, shift, apply NRZI, track stuffing and update a CRC. As
separate instructions that does not fit; as side effects of `SHIFT` it is free.

USB also breaks fixed loop counts -- stuffing makes a byte take 8 *or* 9 bit times -- so
hardware stuffing is what keeps `SETC`/`BRNZ` usable.

### Streaming mode — the queue's second producer

*(Iteration 3.)* Ethernet 10BASE-T is 20 Mbaud Manchester: **2 cycles/symbol at 40 MHz**, at
which no instruction count satisfies the sustained throughput rule. So do not build a second
output path -- **change who fills the queue**:

    normal:     sequencer  ──appointments──►  queue ──► pins
    streaming:  shift path ──appointments──►  queue ──► pins
                    ↑ fed from the TX FIFO at a fixed rate,
                      through the transform chain

One output path, two producers. In the ISA it is a flag on `SHIFT`, reusing the 16-bit field
as a byte count:

    SET   cfg.bitrate, 2
    SET   cfg.transform, MANCHESTER|CRC32
    SHIFT tx {stream, n=64}        ; stream 64 bytes autonomously
    WAITPIN stream_done, 1

This is **PIO's autopull taken all the way** -- not "hardware refills the register" but
"hardware runs the whole transfer" -- and it costs one flag bit.

**Scope, honestly: TX is feasible, RX is not.** Receiving 10BASE-T needs clock recovery from
an incoming Manchester stream (oversampling well above 20 MHz), a different class of problem
from everything else here. 10BASE-T also wants differential drive through a transformer, so
a couple of resistors and a magnetic on the dev board. The position is: *the architecture
supports 10BASE-T TX, the datapath and cycle budget are specified, firmware is optional.*

## 9. Pin unit

    uio_oe  = 1   drive           (holding the rope)
    uio_oe  = 0   release, high-Z (let go; the pull-up decides)
    uio_out       which way to drive, when driving
    uio_in        what the wire actually reads

Per-pin mode:

| mode | `SET pin,0` | `SET pin,1` | `SET pin,Z` |
|---|---|---|---|
| push-pull | drive low | drive high | **release (high-Z)** |
| **open-drain** | drive low | release | release |

Open-drain as a *pin mode* rather than a verb is why I2C needed no new instruction for
"release". *(See `verbs.md`.)*

**`SET pin, Z` is required** *(finding from `other-protocols-test.md`)*. In open-drain mode
`SET 1` already means release, which is what made I2C free -- but **SWD and USB are
push-pull with turnaround**, where `SET 1` means drive high and there was no encoding for
"stop driving at all". Three states cost 2 bits of the 8-bit flags field. It is a new
*value*, not a new verb.

### Pin budget

    ui_in  [7:0]   8   input only
    uo_out [7:0]   8   output only
    uio    [7:0]   8   bidirectional -- the only ones that can tri-state

Only turnaround protocols need `uio`:

    uio[7:0]     I2C, SWD, USB, CAN
    uo_out[7:0]  UART TX, SPI SCK/MOSI/CS, JTAG TCK/TMS/TDI, debug
    ui_in[7:0]   UART RX, SPI MISO, JTAG TDO, + host SCK/MOSI/CS

Host port costs 3 inputs and 1 output, leaving ~5 in and ~7 out spare with all 8 `uio`
free.

---

## 9a. Host port

Full design: **[`host-port.md`](host-port.md)**. Without it the chip is a brick -- it
arrives with empty SRAM and no way to be told anything. PIO never needed one; it has an ARM
core on the same die.

**SPI slave, 4 pins** (3 in + 1 out, on the dedicated banks -- it never needs tri-state, and
`uio` is the scarce resource). The host clock means no baud agreement. The TT demo board's
RP2040 is the real host: laptop -> USB -> RP2040 -> SPI -> PE-Chip.

Four jobs, and the third is the one that is easy to overlook:

| job | when |
|---|---|
| load a program into SRAM | halted |
| push data to transmit | running |
| **pop captured edges** | running |
| control -- run / halt / reset | any time |

**Capture readback is not optional.** The logic analyser, auto-discovery and
capture-edit-replay features all depend on timestamps reaching the outside world. The host
port is the workbench's data path, not just a bootstrap.

**Contention rule:** program SRAM is writable **only while halted**. Single-port SRAM does
one thing per cycle, and this avoids dual-port (~2x area) or cycle-stealing. Everything that
must work while running goes through FIFOs instead.

**Reset must land halted**, or the sequencer executes undefined SRAM at power-up.

Cost: ~1,500-3,000 um2, about 0.5% -- comparable to the UART transmitter already built
(3,368 um2), which is much the same machinery.

## 10. Validation so far

Two protocols written out in the real encoding, both passing, both producing corrections.

**`i2c-test.md`** -- the *reacting* stress:

    31 instructions           6% of memory
    5 instructions per bit    vs 500 available -- 100x headroom

-> the sync rule (S6), the second loop counter (S7), the pin field in the queue entry (S5).

**`spi-test.md`** -- the *running ahead* stress, and the first protocol fast enough to
threaten the instruction budget:

    8 instructions            1.6% of memory
    4 instructions per bit, or 2 with side-set
    10 MHz SPI = 5 cycles/bit -- sustainable, but only because of side-set

-> the sustained throughput rule (S6a), the `sample_pin` field and the two-kinds-of-input
distinction (S5, S6).

**`uart-test.md`** -- TX trivial, **RX** the first protocol where the chip does not control
when things happen:

    TX: 6 instructions, 2 per bit vs 434 available
    RX: 6 instructions; the half-bit offset is just a delay value, [651]

-> both halves of a queue entry are optional (S5), and the capture FIFO serves as the
receiver, removing the need for a second sequencer (S5).

**`other-protocols-test.md`** -- the generalisation check, against JTAG, SWD, PS/2, USB LS
and CAN:

| protocol | passes? | needs |
|---|---|---|
| JTAG | yes, unchanged | nothing -- 2 instructions/bit like SPI |
| SWD | yes, **after `SET pin, Z`** | three-state `SET` |
| PS/2 | yes | nothing (RX better via capture) |
| USB LS | **conditionally** | **the shift-path socket**; three-state `SET` |
| CAN | yes | the socket; a hardware read-back mismatch flag |

-> three-state `SET` (S9), the clock-follower category (S6), receive-belongs-on-capture as
a general rule (S5).

**Iteration 2** (`iteration-2.md`) attacked the clock-follower limit with polymorphic
triggers, and the fix unlocked slave mode:

| protocol | mode | verdict |
|---|---|---|
| **SPI slave** | slave | **now full speed** via edge triggers |
| **I2C slave** | slave | **now works** -- needs the compare register + config writes |
| PS/2 | slave | now edge-triggered rather than stalling per bit |

I2C slave also exposed two gaps, both closed without a new verb: address comparison (the
`match` pseudo-pin plus a config-space `SET`) and transmitting a computed CRC (`LOAD` gains
a source field).

**Eleven protocol roles, seven verbs, zero additions.** Every change across two rounds has
been a new *field* or *value*, never a new instruction -- which is the sign the verb set was
derived correctly rather than guessed.

---

## 10a. Area budget

Anchored on measured numbers: **49.0 um2/flip-flop** and **3,368 um2 for the 235-cell UART**,
both from real hardens. Target is 6x4 -> **~550,000 um2 usable**.

| block | contents | area (um2) | % |
|---|---|---|---|
| **program SRAM** | `1P_512x32`, 2 KB -- **measured, not estimated** | **79,720** | **14.5%** |
| **sequencer** | PC + shifter + 2 counters + `now` + full decoder for all 7 verbs -- **measured: 474 cells, 40 flops** | **6,392** | **1.2%** |
| edge queue (**PIFO**) | 16-entry priority queue, min-select tree -- **measured (synth, IHP typ): 40,448 um2, closes 50 MHz at +10.6 ns** (`rtl/pifo.ml`) | **40,448** | **7.4%** |
| capture FIFO | **32** x 32 bits = 1024 flops | 50,176 | 9.1% |
| time base | 32-bit counter + compare | ~2,000 | 0.4% |
| transform socket | ~38 flops + gates | ~3,000 | 0.5% |
| config registers | ~140 bits | ~6,900 | 1.3% |
| pin unit | 24 x (mux + oe + edge detect) | ~1,500 | 0.3% |
| host port | SPI slave + address counter | ~2,500 | 0.5% |
| **subtotal** | | **~177,000** | **~32%** |
| routing / CTS margin (+40%) | | ~71,000 | 13% |
| **total** | | **~248,000** | **~45%** |

**The queue estimate was low.** The rough 25,088 um2 (512 flops) ignored the parallel
min-select comparators and the first-free encoder; synthesised to IHP cells the PIFO is
**40,448 um2** (+61%). A useful correction, and it still fits at 7.4% of the 6x4 budget.
Timing note: the naive *linear* min-select synthesised to a ~23 ns ripple (missed 50 MHz);
rebuilding it as a **balanced tree** (`rtl/pifo.ml`) closes 50 MHz with +10.6 ns slack --
OpenSTA caught the mistake, the fix was verified.

**Three of the largest blocks are now measured, not estimated**: the program SRAM (79,720 um2)
and the sequencer (6,392 um2), both hardened clean through the real flow on
`ihp-sg13cmos5l`, and the PIFO queue (40,448 um2, synth + STA). Their sum is ~126,560 um2 ~
23% of the 6x4 usable budget. The sequencer estimate had been 4,293 um2, so the guess was ~50% low --
worth remembering when reading the remaining estimates.

**Timing is validated too.** The sequencer closes with **+9.59 ns of a 20 ns period**, i.e.
a ~10.4 ns critical path, good for roughly **96 MHz**. It is the deepest logic in the design
(a 7-way decode feeding the PC), so 50 MHz has real margin.

**It fits with ~55% spare.** Depths were raised in iteration 5 -- capture from 8 to 32,
because capture depth is what makes the logic analyser and auto-discovery genuinely useful,
and the queue from 8 to 16 (it only needs to cover the ~4-entry inter-byte gap). Even doubling every estimate lands at ~64%. The measured SRAM
is the largest single item and the only number that is not a guess.

### Queue depth and why flip-flops, not SRAM

Depth is set by the **inter-byte gap** (~4 entries of runway), not the bit rate:

    8 entries    256 flops    12,544 um2    2.3%      <- chosen
   16 entries    512 flops    25,088 um2    4.6%
   32 entries   1024 flops    50,176 um2    9.1%

SRAM looks tempting -- a `64x16` macro is 15,240 um2 for 1,024 bits versus 25,088 for 512
bits in flops -- but a queue wants concurrent read and write, and dual-port macros start at
39,384 um2. **Flip-flops win at this size.** The 10x density advantage only pays at kilobyte
scale, which is why SRAM was right for program memory and is wrong here.

### What the headroom could buy

| option | cost | value |
|---|---|---|
| 4 KB program SRAM | +60,000 (11%) | 1,024 instructions |
| a second sequencer | ~+25,000 (5%) | genuine parallel protocols |
| dual-port program SRAM | +80,000 (15%) | host loads while running |
| even deeper capture (64) | +50,000 (9%) | longer captures still |

Keeping ~55% free is deliberate: estimates are estimates, routing on a 6x4 tile *with a
macro* is not free, and in a solo build schedule margin is worth more than features.

## 10b. Clock choice: 50 MHz

| clock | Ethernet symbol | USB LS bit | SPI 10 MHz | UART 115200 |
|---|---|---|---|---|
| 40 MHz | **2.0 cyc** | 26 cyc | 4 cyc | 347 |
| **50 MHz** | 2.5 cyc | **33 cyc** | **5 cyc** | 434 |

Ethernet TX is a stretch goal; every other protocol is a commitment. So **50 MHz** is the
default -- and because all bit rates are config registers, an Ethernet build can simply be
clocked at 40 MHz with no RTL change.

Headroom: the measured UART closed with +13.74 ns of 20 ns (~160 MHz capable) and the SRAM
design with +8.67 ns. The sequencer is deeper logic than either, but there is real margin.

## 11. Open questions

1. ~~Queue depth.~~ **Settled: 8 entries, 32 bits each, in flip-flops** (S10a).
2. **Host port protocol.** SPI slave is the obvious choice. Needs a LOAD/RUN mode switch.
3. ~~Where does `LOAD` source its byte?~~ **Settled in iteration 2:** a 3-bit source field --
   TX FIFO, immediate, CRC register, capture FIFO, or the shift register itself.
4. **Is the delay field wide enough at 16 bits**, or does a clock divider serve better for
   slow protocols and free up encoding space?
5. ~~Ethernet streaming mode.~~ **Settled in iteration 3** (S8): a `stream` flag on `SHIFT`
   makes the shift path a second producer for the queue. TX feasible, RX out of scope.
6. ~~`CALL`/`RET`?~~ **Settled in iteration 3: no.** Two loop counters already solve the
   multi-byte case, which was the actual requirement. Unrolling costs ~7 instructions per
   extra byte against 512 available and realistic programs at ~200. Revisit only if a real
   program runs out of space.
7a. **Transform enable/bypass control** -- exactly which config bits, and whether the chain
   order is fixed or configurable. Fixed is smaller and covers every protocol in the set.
7b. **Capture overflow behaviour** -- stop, or overwrite oldest? A logic analyser usually
   wants "stop on trigger", which implies a trigger condition too.
7c. **Whether to spend the ~68% headroom** on deeper capture now, or keep it as schedule
   margin until the RTL is real.

7. ~~How much arithmetic?~~ **Settled in iteration 3: no ALU.** Everything that wants
   arithmetic is either hardware (CRC in the socket, equality via the compare register,
   decrement via `BRNZ`) or host-side (auto-discovery's GCD). UART RX turned out not to need
   division at all -- the timed-sampling path (`SHIFT rx [651]`, then `[434]`) has no
   arithmetic, and the capture path was an optimisation, not a requirement. Putting a
   divider on a 550,000 um2 die to duplicate what the attached host already has would be a
   poor trade, and an ALU is much harder to formally verify.
