# Design notes

Research feeding Phase 3 (ISA design). Sources: the challenge text, the RP2040
datasheet Chapter 3 (PIO), and the protocol requirements worked out so far.

---

## 1. Cycles per bit — the number that decides the architecture

At a 50 MHz system clock (the Tiny Tapeout template default, `CLOCK_PERIOD: 20` ns):

| Protocol | Bit rate | Cycles per bit | Comfort |
|---|---|---|---|
| I2C standard | 100 kHz | 500 | luxurious |
| UART | 115200 | 434 | luxurious |
| I2C fast | 400 kHz | 125 | fine |
| SPI | 1 MHz | 50 | fine |
| SPI fast | 10 MHz | 5 | tight |
| **USB low-speed** | 1.5 Mbps | **33** | **hard** |
| Ethernet 10M | 10 Mbps | 5 | cut |

**The design rule this implies:** put something in hardware only when the cycle
budget forces you to; everything else stays software.

UART and I2C have hundreds of cycles per bit and are *not* the design driver.
USB at 33 cycles/bit is, because in those 33 cycles you must drive the pin, shift,
apply NRZI, track bit-stuffing, and update a CRC. As separate instructions that is
impossible; as side effects of one shift instruction it is easy.

Both novel features are *derived* from this table rather than invented:
- the **timestamped edge queue** removes timing from the instruction budget
- the **encoding layer** removes encoding from the instruction budget

---

## 2. Protocol → feature ladder

Each rung adds exactly one capability to the one below. This is the skeleton for
Phase 3.1, and it covers every protocol the challenge names.

```
 1.  pin drive + precise timing + shift   →  UART, SPI, JTAG, PS/2 (tx)
 2.  + turnaround / open-drain (uio_oe)   →  I2C, SWD
 3.  + branch on pin value                →  I2C ACK, SWD, CAN arbitration
 4.  + parity                             →  PS/2, SWD
 5.  + bit stuffing + NRZI                →  USB, CAN
 6.  + CRC (5 / 15 / 16 / 32)             →  USB, CAN, Ethernet
 7.  + autonomous streaming mode          →  Ethernet (5 cycles/bit)
```

Note how the challenge's own tiers line up with this:

| Challenge tier | Protocols | Rungs |
|---|---|---|
| "Start with" | UART, SPI, I2C | 1-3 |
| "Stretch goals" | USB LS, 10M Ethernet | 5-7 |
| "Other interesting" | JTAG, SWD, PS/2, CAN | 1-6 |

**The stretch goals are stretch precisely because they need what PIO lacks.** That
is the argument to make in the submission: if this architecture makes USB natural
rather than heroic, it beats the reference design the challenge itself named.

### Per-protocol notes

- **JTAG** — SPI plus a TAP state machine written in firmware. Rung 1. Best
  candidate for the Phase 8 "new protocol, frozen architecture" demo: ~1 day.
- **SWD** — I2C's cousin. One bidirectional data line with turnaround, plus parity.
  If I2C works, SWD nearly works.
- **PS/2** — 11-bit frame, odd parity, and the *device* supplies the clock, so the
  chip must follow an external clock rather than generate one.
- **CAN** — has a requirement nothing else does: during arbitration a node
  transmits and reads the *same wire simultaneously*, and must abort mid-bit if it
  sent recessive but reads dominant. **Read-while-write with a fast reaction.**
  Neither PIO nor most bit-bang designs handle this cleanly -> potential
  differentiator nobody asked for.
- **Ethernet 10M** — rung 7 is not another encoding feature, it is a *different
  execution mode*: hardware streams a whole transfer with no instruction fetch in
  the loop. Still cut for a solo build, but designing so it *could* work costs
  nothing and strengthens the story.

---

## 3. PIO findings (RP2040 datasheet, Chapter 3)

### Shape

- 2 PIO blocks, 4 state machines each
- **32 instructions per block, shared by all 4 SMs** (1-write, 4-read register file)
- Per SM: OSR, ISR (32-bit shift registers), X, Y (32-bit scratch), PC,
  4x32 FIFO each direction, fractional clock divider (16 int + 8 frac bits)
- Nine instructions: `JMP WAIT IN OUT PUSH PULL MOV IRQ SET`
- 16-bit encoding: 3 bits opcode, **5 bits delay/side-set in every instruction**,
  8 bits operands
- One instruction per cycle, always, unless explicitly stalled

Useful area data point from S3.1: *"Each state machine, along with its supporting
hardware, occupies approximately the same silicon area as a standard serial
interface block, such as an SPI or I2C controller."* -> the datapath is cheap;
memory is where area goes.

### Worth stealing (solved problems — skipping them would be arrogance)

- **Delay field in every instruction.** A third of the instruction word spent on
  *when* rather than *what*.
- **Side-set** — any instruction can also drive pins, free, and it still applies
  while the SM is stalled. This is what makes the UART start bit cost 0 instructions.
- **Shift counters with autopull/autopush** — hardware refills/empties the shift
  register at a threshold, so no instructions are spent on FIFO management.
- **Fractional clock divider** — set one SM cycle = one bit period and the program
  needs no counting at all.
- **Pin *direction* as a first-class operation** (`OUT PINDIRS`) — this is how PIO
  does open-drain, and it maps directly onto `uio_oe`.
- **`jmp x--`** — test and decrement in one instruction; the loop primitive.

The 5-bit delay/side-set field is *shared*: `SIDESET_COUNT` splits it. More
side-set pins means a shorter maximum delay. A genuine tradeoff they could not
avoid — worth remembering when budgeting our own encoding bits.

### The walls

| Wall | Consequence |
|---|---|
| 32 instructions per block, shared by 4 SMs | programs must be tiny |
| **No ALU** | cannot compute a CRC |
| 2 scratch registers | almost no working state |
| Delay capped at 31 cycles | longer waits need a loop, burning X or Y |
| SMs cannot share data, only IRQ sync (8 flags) | no data path between SMs |
| No encoding hardware | NRZI, bit stuffing, CRC all bit-banged |
| Timing hand-counted | the programmer writes `[5]` and hopes |

The clearest evidence is S3.6.9, "Addition": PIO adds two numbers by repeatedly
decrementing one register and incrementing another. The datasheet notes *"a full
32-bit addition takes only around one minute at 125MHz."*

Also telling: `OUT EXEC` lets instructions be smuggled through the data FIFO, and
the I2C example uses it to embed STOP/RESTART conditions in the byte stream. That
is a workaround for having no room for real control flow.

Benchmark to beat: **UART TX in 4 instructions** (S3.6.3), with the clock divider
at 8x baud. Four hardware features collapsed a 9-step recipe into 4 instructions:
side-set, the delay field, the clock divider, and `jmp x--`.

### The asymmetry that matters most

PIO-USB and PIO-CAN exist, so how, given no ALU? Because **PIO is not alone on the
die**. It has two ARM Cortex-M0+ cores and a DMA controller beside it:

```
PIO  ->  bit timing, pin wiggling      (needs precision)
ARM  ->  CRC, framing, protocol logic  (needs computation)
DMA  ->  moving data between them
```

**PE-Chip has no CPU beside it.** Nothing to hand a CRC to, nobody to fill the
FIFOs. So either the capability is built in, or those protocols are impossible —
not difficult, impossible.

This reframes the encoding layer: it is not a nice differentiator, it is **the
thing that replaces the ARM core**, and the reason a standalone design can work at
all. Same pattern applies to the capture FIFO — the datasheet's logic-analyser
example needs "PIO + DMA + system RAM"; ours would be self-contained.

Shape of the advantage: not "smaller and cleverer than PIO" (they have had years to
polish that) but **self-sufficient** — SRAM instead of 32 instructions, hardware
encoding instead of a CPU next door, timestamps instead of hand-counted cycles.

---

## 4. Novelty candidates

Ranked by how well they answer *"show us anything else your architecture makes
possible that we haven't thought of."*

1. **Capture → edit → replay.** The timestamped edge queue (output) pointed at the
   timestamped capture FIFO (input). Sniff an unknown bus, get exact edge timings,
   modify them, play them back bit-for-bit. Turns the chip from a protocol
   *emulator* into a protocol *workbench* — analyser, glitch injector and emulator
   in one. Costs no extra hardware; it is two planned blocks connected.
   Directly serves the challenge's *"hardware debugging and reverse engineering,
   which is a good part of what we do."*

2. **Protocol auto-discovery.** Sniff an unknown bus and report protocol + bit
   rate, with no ML needed:
   - bit period = **GCD of the intervals between edges** (a few subtractions)
   - one line, idle high, bursts, no clock -> UART
   - a line with steady periodic edges + others changing near them -> SPI, and
     that line is SCK
   - exactly two lines with **slow rising edges but fast falling edges** -> I2C.
     The RC rise of an open-drain pull-up is a fingerprint no push-pull protocol
     has.

3. **CAN arbitration done properly** — read-while-write with mid-bit abort. Nobody
   asked for it; PIO cannot do it cleanly.

4. **Coverage-directed test generation** (off-chip). Steer `Base_quickcheck`
   program generation toward unexercised parts of the design instead of sampling
   uniformly. The challenge explicitly invites *"AI-assisted verification"*; this
   is the legitimate version of that.

### Explicitly rejected: ML on-chip

- **Area** — the 8-bit counter cost 53 cells of a ~24-32K budget. A MAC unit plus
  weights would eat a serious fraction, to do a job a GCD does better.
- **Determinism** — the entire value proposition is exact timing; a learned policy
  is the opposite of a guarantee.
- **Verification** — a neural net's timing behaviour cannot be formally verified,
  which would weaken the strongest card in the submission.

---

## 5. Open questions for Phase 3

- How many scratch registers? PIO's 2 is painful, but each 32-bit register is 32
  flip-flops. Decide from firmware written in the emulator, not from taste.
- Fixed or variable instruction width? Fixed is simpler to decode and to formally
  verify; variable packs more into SRAM.
- Is the delay field per-instruction (PIO style) or does the edge queue replace it
  entirely? Possibly both: delay for control flow, queue for waveform output.
- How do programs get in? No host CPU, so a loader over the dedicated pins —
  probably SPI slave. Affects the pin budget.
- Does the streaming mode (rung 7) share the datapath with instruction execution,
  or is it a separate path?
