# PE-Chip vs RP2040 PIO — the programmable-protocol baseline

> **Checklist item G7 (P1).** RP2040 PIO is the best-known "programmable protocol" engine in
> the field, so it is the honest baseline to measure against: a shipping, high-volume, well-
> tooled block that bit-bangs UART, SPI, I2C, WS2812 and much else from a tiny program. This
> note compares the two on **program size, timing resolution, and protocol coverage**, states
> plainly **where PIO wins**, isolates **where PE-Chip's model is structurally different**, and
> turns the comparison into build guidance.
>
> Claim discipline (STANDARD.md §I5): PE-Chip numbers are cited to `docs/architecture.md`,
> `docs/expressiveness.md`, `lib/isa/isa.ml` and ROADMAP; PIO numbers are from the RP2040
> datasheet (§3 PIO) and are used as a fixed, external reference. Nothing here is a measured
> head-to-head yet — G7's "Done when" is a program-size/resolution/capability table built
> against a public PIO emulator, and this document is that table plus its reasoning. Where a
> PE-Chip feature is "adopted (ISA v2)" rather than built, it says so.

---

## 1. Architecture, side by side

| axis | RP2040 PIO | PE-Chip |
|---|---|---|
| **Instruction set** | 9 instructions (`JMP`, `WAIT`, `IN`, `OUT`, `PUSH`, `PULL`, `MOV`, `IRQ`, `SET`) | 7 verbs (`SET`, `SHIFT`, `LOAD`, `SETC`, `BRNZ`, `BRPIN`, `WAITPIN`) — `isa.ml` |
| **Program memory** | 32 instructions **shared across the 4 SMs** of a PIO block (two blocks on the die) | 512 instructions (2 KB SRAM, 32-bit words), per the single sequencer — arch §4 |
| **Concurrency** | **4 independent state machines** per block, each with its own PC, 2 scratch regs (X, Y), shift regs, FIFOs — true parallel hardware | **1 thread in v1** issuing into one shared queue; **4 hardware threads are A8 (P0), not built** — ROADMAP A8 |
| **Timing mechanism** | **Per-SM clock divider** (16-bit int + 8-bit frac) sets the cycle; each instruction is **1 cycle + a packed delay (0–31 cycles)**; **side-set** drives 1–5 pins *within* the instruction word, sub-instruction | **Appointment queue**: `(Δt, pin, value, sample)` played out by a free-running time base; timing is **data in the operand**, decoupled from instruction count — arch §1, §5 |
| **What "one tick" is** | one SM clock = sysclk / divider; resolution is **set per SM by the divider**, down to ~8 ns at 125 MHz, coarser when divided | one clock = **20 ns @ 50 MHz** (10 ns if A12 → 100 MHz); one cycle is the finest expressible step — arch §10b |
| **Input handling** | `WAIT` on a pin/IRQ; `IN` shifts pins into the ISR; autopush spills the ISR to the RX FIFO; sampling is at instruction time on the SM clock | `WAITPIN`/`BRPIN` (synchronous read **after a full queue drain** — arch §6) **and** a scheduled `sample_pin`/`sample_offset` in a queue entry (sampled at the appointed instant — arch §5). Edge-triggered appointments live in an armed set for slave roles |
| **Host / data path** | **2 FIFOs per SM** (TX + RX, 4×32 bits, joinable to 8), fed/drained by **DMA** or the Cortex-M0+; autopull/autopush move the shift registers automatically | **Host SPI-slave port** (program load + TX data in + capture readback) — arch §9a; a TX FIFO exists; a host-readable **RX FIFO is A4 (P0), not built** — ROADMAP A4 |
| **Receive** | a second SM, or autopush + DMA | the **capture FIFO timestamps edges autonomously** and *is* the receiver — one block serves logic-analyser + RX, no second context — arch §5 |
| **Line coding / CRC / stuffing** | none — the CPU or DMA/PIO tricks must compute NRZI/stuffing/CRC; PIO has no CRC unit | a **bypassable transform socket** (configurable-polynomial CRC, bit-stuff, NRZI/Manchester) chained `CRC → stuff → encode` as side effects of `SHIFT` — arch §8 |
| **Scheduling structure** | each SM is an **independent timer + FSM**; no cross-SM time ordering | a **16-entry PIFO** (priority queue keyed on absolute fire-time) merges many pin timelines into one exact time-ordered stream — arch §5 |
| **Companion** | lives beside a dual Cortex-M0+; relies on it for setup, CRC, buffering | **standalone** — no CPU on the die; the sequencer must keep its own queue fed (the reason program memory is SRAM, not flops — arch §1) |

Two framing points from this table:

- PIO and PE-Chip are close in *spirit* (small verb set, timing-centric, pin-oriented) but
  differ in *where the timing lives*. PIO puts a **timer per state machine** and expresses a
  delay as "stall N cycles between instructions." PE-Chip puts a **single time-ordered queue**
  and expresses a delay as a **data field on an appointment** that a free-running base plays
  out. That one difference propagates through the entire comparison below.
- PIO is a block *inside* a microcontroller; PE-Chip is the *whole* chip. Much of what PIO
  offloads (CRC, buffering, baud math) PE-Chip must do itself, which is why it carries a
  transform socket and an SRAM program store PIO never needed (arch §1, §8).

---

## 2. Capability comparison — same protocols, both ways

Program sizes for PIO are the canonical pico-examples / datasheet figures (instructions out of
the 32-word memory). PE-Chip sizes are the worked firmwares in the test docs cited by arch §10.

| protocol | PIO | PE-Chip | notes |
|---|---|---|---|
| **UART TX** | ~4 instr; often a full UART in <10 | 6 instr, 2/bit (`uart-test.md`, arch §10) | Both trivial. PIO's autopull + DMA stream bytes with zero CPU; PE-Chip streams from its TX FIFO. Even. |
| **UART RX** | ~7–8 instr; a **second SM** (datasheet explicitly spends one on TX vs RX) | 6 instr; or **zero instructions** via the capture FIFO timestamping edges — arch §5 | PIO's RX runs on its own SM in parallel, which is clean and real; PE-Chip's capture-as-receiver avoids a second context but in v1 there is only one context anyway. Different costs, both work. |
| **SPI master** | ~2 instr with side-set (SCK on side-set, data on `OUT`) | 8 instr, 2/bit with side-set; 10 MHz = 5 cyc/bit, sustainable only via side-set (`spi-test.md`, arch §6a, §10) | PIO is tighter and faster here (125 MHz base, side-set clock). This is a PIO strength — see §3. |
| **SPI slave** | an SM clocked by the external SCK; natural fit | works via **edge-triggered appointments** (arch §5), full speed since iteration 2 | Both do it. PIO's per-SM external-clock mode is the more natural match. |
| **I2C** | ~15 instr + side-set + IRQ tricks; open-drain needs pindirs juggling and is famously awkward | 31 instr, 5/bit, 100× headroom (`i2c-test.md`, arch §10); **open-drain is a pin mode, not code** (arch §9) | PE-Chip's open-drain-as-config and the `match` pseudo-pin for address matching make I2C (incl. slave) less contorted; PIO's I2C is a known sharp-edged example. Edge to PE-Chip on *expression*, not speed. |
| **WS2812 / WS2811** | the canonical PIO demo: ~3–4 instr, side-set carries the bit timing precisely | implemented (`test/breadth`); pure timed output schedule, bounded Δt edges — expressiveness §8 | PIO's WS2812 is the poster child and is extremely compact thanks to side-set sub-instruction timing. Even-to-PIO on compactness. |
| **Servo / PWM** | a few instr + divider; long periods via divided clock + X/Y counts | PWM duty + servo implemented, but a **true 20 ms servo frame exceeds the 16-bit horizon** today — only fits at reduced scale until 32-bit time (A1) — expressiveness §8 | **PIO wins cleanly today**: its clock divider makes 20 ms periods free; PE-Chip's 16-bit time base wraps at 1.31 ms until A1 lands. Honest limitation. |
| **Precise multi-pin simultaneous edges** | side-set drives up to 5 pins **in the same cycle as** the instruction — genuinely sub-instruction and exact | the **`chain` bit** fires grouped appointments on one clock edge; the PIFO merges independent pin timelines into one ordered stream — arch §5 | Both can place coincident edges. PIO does it within one SM's pins via side-set; PE-Chip does it *across arbitrary pins from one queue* via `chain` + the PIFO tie-break. Different reach (see §4). |
| **Out-of-order / future scheduling** (schedule pin A at T+300, pin B at T+120, pin C at T+450 from one program, out of emission order) | **not a native operation** — each SM is a sequential timeline; you fake it with multiple SMs + hand-aligned dividers, or interleave by hand | **native**: push appointments in any order; the **PIFO reorders by absolute fire-time** and merges them — arch §5, expressiveness §1 | This is the one PIO structurally cannot express from a single program. See §4. |
| **Decode / recognition** (one spec → emitter *and* recognizer; prove them inverse) | PIO decodes by bit-banging an RX FSM; no notion of a *proven-inverse* pair; correctness is per-program argument | emit/recognize pair proven inverse exhaustively (69,136 payloads) and symbolically (E8); timing is data **in both directions** — ROADMAP B1/B2/B10 | PIO has no equivalent framing. See §4. |
| **USB low-speed** | done on PIO, but **the M0+/DMA computes CRC5/16 and NRZI/stuffing**; PIO alone can't | 33 cyc/bit, inside the class **iff** NRZI+stuff+CRC run in the transform socket (arch §8) — standalone | PE-Chip's point is doing this *without a CPU next door*; PIO leans on its host (arch §8 "why this replaces PIO's ARM core"). |
| **Ethernet 10BASE-T TX** | Manchester is doable per-SM, CRC32 on the CPU/DMA | TX feasible via **streaming mode** (shift path becomes a second queue producer), CRC32 in socket; **RX out of scope** — arch §8, expressiveness §9 | Comparable where the CPU helps PIO; PE-Chip keeps it on-chip. Both punt on RX clock recovery (PE-Chip needs A3). |

**Reading the table honestly.** On the bread-and-butter fast serial protocols (SPI, WS2812,
simple UART) PIO is at least as compact and often faster, because side-set + a high base clock +
a per-SM divider is a superb fit for "emit a tight, regular bitstream." PE-Chip pulls ahead on
protocols where *expression* matters more than raw rate — open-drain I2C, out-of-order
multi-pin scheduling, standalone line coding — and on the two capabilities PIO has no construct
for: future/out-of-order scheduling and the proven-inverse emit/recognize pair.

---

## 3. Where PIO wins — stated plainly

PIO is real, shipped silicon in hundreds of millions of units, and it beats PE-Chip on several
axes that matter:

1. **Sub-instruction timing via side-set, at a high base clock.** Side-set drives up to 5 pins
   *in the same cycle as* the instruction, and the 125 MHz base with a per-SM fractional divider
   gives fine, independently-chosen resolution per peripheral. For tight regular bitstreams
   (SPI, WS2812) this is simply excellent and is tighter than PE-Chip's one-edge-per-cycle model.
   PE-Chip's own docs lean on side-set to make 10 MHz SPI fit (arch §6a) — the idea is borrowed.
2. **Four real state machines = genuine hardware parallelism, today.** PIO runs UART + SPI + I2C
   at once, each on its own SM with its own divider and FIFOs, with no scheduling argument
   needed. PE-Chip's concurrency is **A8, unbuilt** — v1 is a single thread (ROADMAP A8). This
   is PIO's biggest concrete advantage right now.
3. **DMA + autopush/autopull.** Bytes move between memory and the shift registers with zero
   instructions and zero CPU, at memory bandwidth. PE-Chip's "streaming mode" (arch §8) is the
   same idea taken further in principle, but PIO's version is mature, general and shipping.
4. **A CPU on the same die.** CRC, buffering, baud agreement, protocol state and parsing all sit
   one bus away on a Cortex-M0+. PE-Chip must carry a transform socket and 2 KB of SRAM precisely
   because it has **no such companion** (arch §1). For anything that wants real computation, PIO
   plus its CPU is far more capable than PE-Chip alone.
5. **Mature tooling and ecosystem.** `pioasm`, SDK integration, countless worked examples,
   community libraries, silicon you can buy for a dollar. PE-Chip has a toolchain in progress
   (ROADMAP D) and no silicon back (simulation sign-off only).
6. **Timing resolution headroom.** 125 MHz base vs PE-Chip's 50 MHz default — PIO's finest step
   is ~2.5× finer before PE-Chip's A12 100 MHz option, and side-set makes even that understate
   the gap for coincident edges.

None of this is a footnote. If the task is "emit a fast regular bitstream on a Pi Pico," PIO is
the right tool and PE-Chip is not competing for that job.

---

## 4. Where PE-Chip's model is structurally different

These are not "PE-Chip is faster" claims — PIO wins on speed. They are capabilities that follow
from the *appointment-queue* model and that a per-SM-timer design cannot express without adding
machinery it does not have:

1. **Out-of-order, time-ordered scheduling from one queue (the headline).** A PIO SM is a
   **sequential timeline**: instruction *k* happens, then instruction *k+1*. To make pin A fire
   at T+300, pin B at T+120 and pin C at T+450 you must hand-order and hand-count them, or spend
   separate SMs with hand-aligned dividers. PE-Chip pushes the three appointments in *any* order
   and the **16-entry PIFO sorts them by absolute fire-time** and merges them into one exact
   stream (arch §5, "the strongest novelty-per-gate in the design"). **One queue, many pins,
   out of emission order** is the single capability a per-SM-timer design cannot match without
   becoming a scheduler. (→ ROADMAP B's novelty stack; the PIFO is the citeable primitive,
   Sivaraman SIGCOMM'16, at N=16.)
2. **Timing as data in both directions, with a proven-inverse pair.** Outputs are scheduled
   appointments; inputs become **timestamped edges on the capture path** (the same block
   backwards — arch §5). From one protocol spec the DSL compiles **an emitter and a recognizer**
   proven inverse — exhaustively over 69,136 payloads and **symbolically** for parametric UART/
   SPI families (E8). PIO has no notion of a proven-inverse emit/decode pair; its RX is a
   hand-written FSM whose correctness is re-argued per program. (→ ROADMAP B1, B2, B10.)
3. **Per-firmware schedulability certificate.** The toolchain's certifier refuses firmware that
   could miss a deadline, printing worst-case slack and the offending appointment (B3). The
   admission test is explicit: `instructions-per-bit × 2 ≤ cycles-per-bit` **and** the runway
   condition A2 (arch §6a; expressiveness §4). PIO timing correctness is a property the
   programmer hand-verifies per program — "count the cycles including the instructions
   themselves" (arch §1) — with no tool that rejects an unschedulable program.
4. **Formal proofs tied to the model.** Queue occupancy bound by k-induction, the timely-
   delivery theorem in z3 under A1/A2, wrap-safe time (A1), backpressure no-loss (A5), symbolic
   inverse (E8) — and the roadmap's target of discharging these on the *generated RTL* (E1–E6).
   The appointment model is what makes "prove timing once, and no program can violate it" (arch
   §1) possible; under PIO, correct timing is a per-program obligation. (→ ROADMAP B4 temporal
   isolation, E1–E9.)
5. **Receive belongs on the capture path, not a second context.** Because a recorded edge has
   the same shape as a scheduled one, the capture FIFO's output *is* the edge-queue's input
   format (arch §5). PIO's datasheet spends a **second state machine** on TX-vs-RX of one
   interface; PE-Chip gets RX, a logic analyser, and capture→edit→replay from one block. This is
   a direct area argument against the per-SM approach (arch §5, "a direct area win over PIO").

The through-line: PIO decentralizes timing into **four independent timers**; PE-Chip
centralizes it into **one ordered scheduler**. The decentralized design is faster per channel
and parallel today; the centralized design can express cross-channel, out-of-order, provable
timing that the decentralized one structurally cannot.

---

## 5. What this tells us to build

PIO is the proof that a small programmable engine is the right shape — and its feature set is a
checklist of what PE-Chip still owes to be a credible peer rather than a single-threaded
demonstrator:

- **Hardware threads (A8) are the gap that matters most.** PIO's four SMs running UART + SPI +
  I2C concurrently is its most visible win, and PE-Chip answers it only on paper today. A8 (N
  program contexts into the one shared queue, each with a pin-ownership mask and a reserved
  queue quota) is exactly the feature — and because they share *one* PIFO, PE-Chip can then
  claim what PIO cannot: **provable temporal isolation** between concurrent protocols (B4/E7).
  The PIO comparison is the strongest argument for prioritizing A8 + B4.
- **A host-readable RX FIFO (A4) is table stakes.** PIO pairs every SM with TX *and* RX FIFOs
  reachable by DMA. PE-Chip has the TX side and the capture path but **no host-readable RX FIFO
  yet** (A4, P0). Received bytes must reach the outside world the way PIO's autopush + DMA make
  routine; A4 closes that.
- **Keep borrowing side-set, and keep the A12 100 MHz option open.** Side-set is already
  load-bearing for 10 MHz SPI (arch §6a). PIO's 125 MHz base is a reminder that resolution is a
  competitive axis; A12 (100 MHz, 10BASE-T half-bit = 5 cycles) narrows the gap and should be
  justified by post-route STA, not dropped.
- **Lean into the two things PIO can't do, don't chase the things it does well.** Don't try to
  out-WS2812 PIO. The defensible, memorable wins are **out-of-order multi-pin scheduling from
  one queue** and the **proven-inverse emit/recognize pair with a schedulability certificate**.
  Those map to G4 (area per concurrent protocol vs a per-pin-timer design) and the B-stack, and
  they are where the G7 narrative should point.

---

## 6. The sharpest contrasts (summary for G7)

1. **Scheduling model.** PIO = four independent per-SM timers, each a sequential timeline;
   PE-Chip = one 16-entry PIFO that reorders appointments by absolute fire-time. Decentralized-
   and-fast vs centralized-and-ordered.
2. **Timing expression.** PIO expresses delay as "stall N cycles between instructions" (you
   hand-count, including the instructions themselves); PE-Chip expresses it as a **data field**
   on an appointment, decoupled from instruction count — so adding an instruction never changes
   a waveform.
3. **Concurrency, today.** PIO ships four real state machines; PE-Chip v1 is a single thread
   (A8 unbuilt) — PIO's clearest present-day advantage.
4. **Receive & recognition.** PIO spends a second SM on RX and has no proven-inverse decode;
   PE-Chip's capture FIFO *is* the receiver and the DSL emits a proven-inverse recognizer.

**The single clearest place PE-Chip's model beats a per-SM-timer design:** *out-of-order,
time-ordered scheduling of many pins from one program.* Push `(A, T+300)`, `(B, T+120)`,
`(C, T+450)` in any order and the PIFO plays them back in exact time order, merging independent
pin timelines into one stream (arch §5). A per-SM-timer design has no structure that does this —
it must dedicate a timer per timeline and hand-align them. That is the capability that makes
PE-Chip a *scheduler* rather than a bit-banger with a delay field, and it is the right centre of
gravity for the G7 story.

---

*Status: analysis for G7 (P1). PE-Chip figures cite `docs/architecture.md`, `docs/expressiveness.md`,
`lib/isa/isa.ml` and `ROADMAP.md`; PIO figures are the RP2040 datasheet (§3) used as an external
reference. The quantitative head-to-head against a public PIO emulator (G7 "Done when") is the
next step; this document frames it and states the expected result with its reasoning.*
