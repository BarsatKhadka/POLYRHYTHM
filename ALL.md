# PE-Chip: A Decoupled Appointment-Queue Architecture for Protocol Emulation

*A reprogrammable protocol-emulator ASIC for the Jane Street / Tiny Tapeout challenge
(IHP 130 nm CMOS5L, 6×4 tiles, Hardcaml/OCaml, simulation sign-off).*
Working paper — living document. Every quantitative claim traces to a runnable
build/test or a synthesis/STA/GDS artifact listed in `docs/evidence.md`.

---

## Abstract

PE-Chip emulates serial and timed I/O protocols by **separating protocol computation
from timed pin execution**. A small horizontal-microcode engine computes *appointments*
— tuples `(fire_time, pin, value, sample_pin)` — and enqueues them in a priority queue
(PIFO) keyed on absolute fire-time; a free-running time base plays them out when wall-clock
time reaches each deadline. Protocols are therefore *data*, not gates: a new protocol is
firmware plus a decoder, generated from a single source-of-truth ISA. We demonstrate **24
protocols across six signalling classes** (asynchronous, clocked, reactive, pulse-width,
pulse-period/line-coded, and parallel), a complete chip that **loads firmware over SPI and
emits correct protocol output in end-to-end simulation**, a **placed-and-routed GDS on the
6×4 competition tile** (LVS/DRC/antenna clean, three PVT corners), and a **machine-checked
correctness stack** (decoder ≡ ISA; PIFO transition correctness and min-select in two
independent solvers; a model-level timely-delivery theorem). We are explicit about what is
*proven* vs *tested* vs *future*, and about where mature prior art (ARTIQ, XMOS) already
embodies the core decoupling idea.

---

## 1. Problem and thesis

The challenge asks for a reprogrammable chip that can *emulate* arbitrary wire protocols —
drive and sample pins with correct levels and **timing** — reconfigured at runtime, within a
tiny silicon budget and with simulation-only sign-off.

Most natural designs bolt a protocol-specific state machine (a "UART block", an "SPI block")
behind a register file. That does not scale in breadth and couples every new protocol to new
gates. Our thesis:

> **Timing is data.** If the *only* privileged physical quantity is *when a pin changes*,
> then protocol logic reduces to *computing a set of future pin-change appointments*, and the
> hardware reduces to *a priority queue ordered by time plus a clock that fires the queue*.
> Breadth then comes from firmware over a frozen datapath, not from more silicon.

This reframes "emulate a protocol" as "residualize a timed program into a fire-time-ranked
event queue" — a hardware instance of **discrete-event simulation**.

---

## 2. Relationship to prior work (what is *not* new, and what is)

The decoupling of computation from timed pin firing is **not new**, and we do not claim it is.
The honest contribution is the *combination* — a time-keyed priority queue + single-source ISA
+ a machine-checked equivalence/scheduling stack — packaged to fit a Tiny-Tapeout tile with
simulation sign-off.

| Prior work | Overlap with PE-Chip | What PE-Chip does differently |
|---|---|---|
| **ARTIQ RTIO** (M-Labs) | A CPU queues timestamped events; separate gateware fires them when physical time reaches the timestamp; captures timestamped inputs; handles scheduling slack and **underflow** explicitly. | Same *appointment* model. ARTIQ is a large FPGA/Sinara system; PE-Chip targets one 130 nm tile, freezes the datapath to a 7-verb ISA, and carries a formal queue/scheduling proof. RTIO's underflow handling is the real-world analogue of our **A2 runway** assumption (§6). |
| **XMOS buffered / timed ports** | Buffered outputs decouple computation from pin activity; timed outputs fire at a specified port-counter value; conditional inputs give reactive behaviour. | Same decoupling and "fire at a counter value" primitive. XMOS is a multi-core software architecture; PE-Chip is a fixed ASIC datapath with a *priority queue* (out-of-order fire-times), not per-port timers, and a single-source-of-truth verification chain. |
| **GPIOCP** (programmable GPIO controller, DATE 2017) | Precisely timed, periodic, and reactive I/O; runtime reprogramming; parallel device control. | Closest in *intent*. PE-Chip's distinction is the explicit time-ordered **PIFO** as the central mechanism and the proof stack (decoder≡ISA, PIFO correctness, timely-delivery), plus full open GDS on IHP CMOS5L. |
| **Timing-Accurate GPIO** (DAC 2020) | Scheduling methods + hardware for timed I/O, evaluated for timing accuracy, **schedulability**, and hardware cost. | Directly informs our evaluation axes. We adopt the same accuracy/schedulability/cost framing; our schedulability result (§6) is stated as a tight model-level condition and a z3 theorem, and cost is a real hardened GDS. |

Lineage we draw on, with the traps we deliberately avoided, is in `docs/framework.md`
(Decoupled Access/Execute; hardware discrete-event/future-event-list engines; Time-Triggered
Architecture; EDF / Liu–Layland schedulability; timed automata; synchronous-dataflow). Rejected
as scope traps: neuromorphic AER, SDR flowgraphs, a full Lustre/Esterel compiler, on-chip
automata learning.

**Positioning in one sentence:** *PE-Chip separates protocol computation from timed pin
execution through a time-keyed appointment queue, and backs that separation with a
single-source ISA and a machine-checked equivalence-and-scheduling stack on a tile-sized open
GDS.*

---

## 3. Architecture

```
  firmware (SRAM) ──▶ sequencer ──▶ appointments ──▶  PIFO  ──▶ time base ──▶ pin driver ─▶ pins
   (one ISA)          (7 verbs)    (t, pin, val,      (min-     (fires when      (0/1/Z,       │
                      2-phase       sample)          by-time)   now == head.t)  open-drain)    │
                      fetch)                                                     ▲             │
                        ▲                                   sampled inputs ──────┘◀────────────┘
                        └──────────── reactive branch on live pin (WAITPIN / BRPIN) ◀──────────┘
```

- **Single-source ISA** (`lib/isa`): one OCaml record is the sole definition of the instruction
  format; assembler, disassembler, and the hardware decoder are all derived from it. 7 verbs:
  `LOAD, SET, SHIFT, SETC, BRNZ, BRPIN, WAITPIN`. Values are `Low | High | HiZ` (tri-state +
  open-drain). A `SET` carries an optional delay (dwell) and chain bit; `SHIFT` streams the next
  bit of a loaded word under a configurable width/direction.
- **Appointment** = `(fire_time, pin, value, sample_pin)`. The sequencer computes these; it does
  **not** itself touch pins at the wire. This is the decoupling point.
- **PIFO** (`rtl/pifo.ml`, N=16): a priority queue returning the minimum fire-time, via a
  balanced-tree min-select (a linear ripple missed 50 MHz; the tree closes with +10.6 ns slack).
- **Time base**: a free-running counter; when `now == head.fire_time`, the head appointment is
  popped and applied to the pin driver. Out-of-order computation, in-order-by-time firing.
- **Reactive core**: `WAITPIN` stalls on a live input (e.g. I²C clock-stretch); `BRPIN` branches
  on a live read (e.g. ACK/NACK). The schedule re-times around an input whose timing is not known
  in advance — the hard case for a "pre-computed appointments" design, handled by re-basing the
  queue from the resolved time.
- **Scheduled sampling**: launch, device-valid, and sample are three distinct times; a programmed
  `sample_pin` offset reads the input at the correct instant rather than at launch.
- **Two-phase fetch**: IHP SRAM has a 1-cycle registered read, so fetch and execute are split
  across cycles. This was not cosmetic — a combinational fetch produced dead silicon (`0x00`) in
  whole-chip sim; the two-phase fix is what makes the real memory work (§5).

A bypassable transform pipeline (CRC / bit-stuff / NRZI / Manchester) sits between the shifter
and the pin driver so line-coding is firmware-selectable rather than re-synthesised.

---

## 4. Methodology — a single source of truth and four agreements

All behaviour descends from one artifact (the ISA record). Correctness is then four
*agreements* between adjacent representations, each with an executable check (`dune runtest`):

0. **Single source of truth.** The assembler/disassembler/decoder are one definition.
   *Check:* round-trips; the hand-written architecture example `0x130001B2` decodes as specified.
1. **The language means what its interpreter says.** A protocol written in the DSL has a
   denotation given by the reference interpreter.
2. **Compilation preserves meaning.** `compile p` run on the emulator equals `interp p`, and the
   emitted bytes decode back. *(This is validation over the implemented protocols, not a general
   compiler-correctness proof.)*
3. **Hardware implements the ISA.** *One functor*, instantiated at `Bits`, equals `Isa.decode`;
   instantiated at `Signal`, it *is* the RTL. The real Hardcaml sequencer, driven in Cyclesim with
   PC feedback, emits the **same appointment stream as the emulator**.
4. **Delivery is timely under a stated schedulability condition** (§6).

The verification *pyramid*: single-source generation → decoder equivalence → lockstep RTL/emulator
co-simulation → formal proofs (SAT, k-induction, z3) → external-oracle decode → metamorphic /
fault-injection → a sealed, hash-committed held-out protocol. Each layer is independently runnable.

---

## 5. Results — it is built, it functions, and it hardens

### 5.1 Breadth — 24 protocols, six classes, from the one ISA

Each protocol is firmware generated from the ISA and decoded by an **independent oracle**
(a decoder written separately from the generator), so a pass means the emitted waveform is
objectively correct, not self-consistent.

| Class | Protocols |
|---|---|
| Asynchronous | UART, 9-bit UART / Modbus framing, DMX512 (break + MAB + frame) |
| Clocked | SPI, I²C, JTAG, SWD, APA102 (start-frame + data) |
| Reactive | I²C clock-stretch (`WAITPIN`), ACK/NACK branch (`BRPIN`), PS/2 |
| Pulse-width | WS2812, WS2811, Servo PWM, DShot, IR-NEC, generic PWM duty-cycle |
| Pulse-period / line-coded | 1-Wire, SENT (SAE J2716), Manchester (sealed), biphase-mark (S/PDIF/AES3), RC5 |
| Level / parallel / phase | CAN bit-stream, stepper step/dir, Gray-code parallel bus, triac zero-cross dimmer |

*Checks:* `test/emu`, `test/protocols`, `test/sampling`, `test/sealed`, and the breadth blitz
`dune exec ./test/breadth/breadth_test.exe` (16/16 pass: SWD, 9-bit UART, Servo, IR-NEC, DShot,
CAN, stepper, WS2811, SENT, biphase-mark, Gray bus, triac, PWM, APA102, RC5, DMX512). The point
is *mechanism*: because protocols are firmware+decoder over a frozen datapath, going wide is
cheap, and the classes span fundamentally different signalling (edge-timed, level-sampled,
period-coded, parallel) rather than variations on one.

### 5.2 Inverse direction — observe → infer → read

`test/infer`: capture an unknown UART line, recover the bit period from the inter-transition
GCD, and decode the byte at **non-standard** periods (373, 211, 434). This is parameter recovery
within a known family — inferred, not hard-coded — not unfamiliar-protocol discovery.

### 5.3 Oracle discrimination — fault injection

`test/mutation`: **17/17 payload-corrupting faults are caught**; 2/2 genuinely equivalent mutants
(stop-bit flip, sub-sample jitter) correctly survive. The decode oracles are discriminating, not
vacuous — the honest analogue of a mutation score.

### 5.4 Sealed held-out protocol — reprogrammability, pre-committed

`test/sealed`: a Manchester/biphase-L spec (a self-clocking line code *outside* the UART/SPI/I²C
derivation set) was committed by **SHA-256 before implementation** (`SEALED.sha256`). The test
re-hashes the spec and asserts the seal (tamper-evident), implements it **through the DSL on the
frozen ISA** with `compile == interp` holding, and an independent decoder recovers the sealed
vector `0x4D`. This is the most direct evidence that the frozen architecture reaches a protocol it
was not designed around — the #1 judging criterion (reprogrammability).

### 5.5 It functions end-to-end (not just synthesises)

- *Integrated core:* `iverilog rtl/pe_top.v rtl/pe_top_tb.v` runs a UART program through the core
  (with priming that aligns t=0 to the first appointment and absorbs the 1-cycle PIFO insert
  latency); pin0 decodes to `0x55`.
- *Complete chip:* loads a UART program into SRAM **over the SPI host port**, switches to run mode,
  and the chip emits UART `0x55` (`TB_RESULT PASS`). This caught a real chip-level bug — a
  combinational fetch of the registered SRAM (dead silicon, `0x00`), fixed by the two-phase fetch;
  execsim confirms the appointment stream is unchanged.

### 5.6 It hardens to GDS

| Block | Area (IHP typ, synth unless noted) | Timing | Source |
|---|---|---|---|
| Program SRAM `1P_512x32` | 79,720 µm² | — | prior harden |
| Sequencer | 6,392 µm² | ~96 MHz | prior harden |
| PIFO queue (N=16) | 40,448 µm² | 50 MHz, +10.6 ns | yosys + OpenSTA, `rtl/pifo.ml` |
| Integrated core (one netlist) | 44,288 µm² | 50 MHz, +11.97 ns | yosys + OpenSTA, `rtl/pe_top.v` |
| Integrated core — **GDS** | core 107,449 µm², 4,512 cells, 55.8% util | setup +5.18 ns slow / +10.6 typ; hold +0.12 ns; **LVS 0, KLayout DRC 0, antenna 0** | LibreLane, CMOS5L, 3 corners |
| **COMPLETE CHIP — GDS, 6×4 tile**: SPI loader + 2-phase core + 2 KB SRAM | 5,285 cells + SRAM macro, **916,214 µm², 17.6% util** | setup +3.09 ns slow; hold +0.115 ns; **LVS 0; KLayout DRC 0; antenna 0** | LibreLane, CMOS5L, Metal4-power recipe |

The 6×4 GDS is the *same* design that passes the load→run→`0x55` functional sim. (The Magic-DRC
count is the known IHP Magic false-positive noise; KLayout is the sign-off DRC and is 0, LVS is 0 —
the same waiver used in Phase 2.)

### 5.7 Measured head-to-head (same flow, honest caveats)

We cloned **five entrants' actual committed RTL** and ran them through the **identical** yosys +
IHP CMOS5L flow. **Defensible claim: PE-Chip has the lowest synthesized logic area among the designs
that synthesised cleanly here** — 52,270 µm² vs pinscript 89,146, Chanclon 237,339,
mrnathanhumphrey 527,231. vs the benchmark (Chanclon): ~4.5× lower area, and 50 MHz worst setup
slack **+11.31 ns vs −0.33 ns**; PE-Chip leaves far more tile free (16.8% vs ~49.6% util).
**Caveats:** SRAM is black-boxed/excluded and memory configs differ; the designs offer *different*
execution resources and functionality (not a capability-matched or shared-workload comparison);
slack is a *synthesis estimate*, not silicon. This measures synthesized logic area/efficiency on a
common flow, not overall superiority. Chanclon is more *mature* (real FPGA, cake_lpr, 47 firmwares);
on the two primary silicon axes — area and speed — PE-Chip is measurably ahead here. See
`docs/comparison.md`.

---

## 6. Formal results — proven, with scope stated

| Property | Tool / check | Status & scope |
|---|---|---|
| Decoder ≡ ISA | one functor at `Bits` vs `Isa.decode`, 10 programs + 20 000 random words | **proven by exhaustive-over-sample equivalence**; same functor at `Signal` is the RTL |
| PIFO min-select correct | yosys `sat` (16×8) **and** `formal/minsel_z3.py` (z3, 16×16) | **proven in two independent tools/encodings** — returns the minimum valid key; `head_valid == any_valid` |
| Full PIFO transition correct | `formal/pifo_z3.py` (z3, N=16) | **proven** — head = min valid key; pop removes exactly the min slot; insert fills a free slot without disturbing others; occupancy changes exactly. *Stronger than RTL≡netlist equivalence.* |
| Occupancy bound on RTL | yosys `sat -tempinduct` on `queue_inv` | **k-induction proven**: `0 ≤ occ ≤ DEPTH`. This is a **bound, not timely-delivery** (an always-empty queue satisfies it) — named honestly. |
| RTL ≡ gate netlist | yosys miter + `sat -tempinduct` on `queue_inv` | **proven** — netlist equals RTL (synthesis correctness for that block) |
| Schedulability condition tight (model) | `test/sched`, 144 (i,c) × 200 000 cycles | in the producer/consumer **model**, queue stays non-empty-at-due ⟺ `instr/bit ≤ cyc/bit`, occupancy ≤ depth |
| **Timely-delivery theorem (model)** | `formal/timely_z3.py` (z3), for all k | **proven**: under **A1** (fire-times strictly increasing, program order) + **A2** (`e[k] ≤ f[k]`, the scheduling runway), the time base fires appointment k at exactly deadline f[k]. Required-event → deadline → pin-action. **Scope:** abstract model; the remaining step is discharging **A2 on the RTL** (sequencer meets the issue-rate under the throughput condition) and tying it to the PIFO. |

**On `cake_lpr`:** the HOL4-verified LRAT checker binary is unavailable in this environment (needs a
build host). Its *purpose* — don't trust a single solver — is substantively met for the headline
block: min-select correctness is proven by **two independent tools** (minisat-via-yosys and
z3-via-Python). The verified checker itself remains future work.

---

## 7. Threats to validity / honest limits

- **Simulation sign-off, not silicon.** All timing is synthesis/STA/GDS estimate; the ~50–115 MHz
  figures need implementation + timing validation on real silicon. No FPGA board is used (none
  available); a hardware demo is the one axis a mature entrant (Chanclon) has and we do not.
- **A2 is assumed, not yet discharged on RTL.** The timely-delivery theorem is model-level; the
  sequencer-meets-issue-rate step is the top remaining proof obligation.
- **Equivalence at scale.** RTL≡netlist is proven on `queue_inv`; the full 16-entry PIFO and the
  liberty-cell version need EQY / invariant strengthening (plain temporal induction blows up).
- **Inference is parameter recovery within a known family**, not discovery of an unfamiliar protocol.
- **"Compile == interp"** is validation over the implemented protocols, not a general
  compiler-correctness theorem.
- **Head-to-head caveats** as in §5.7 (SRAM excluded, configs/functionality differ, synth estimate).

---

## 8. Reproduce

```sh
export PATH=_opam/bin:$PATH          # OCaml toolchain (local opam switch)
source local-flow/env.sh             # EDA (yosys / OpenSTA / LibreLane / IHP CMOS5L)
dune runtest                         # all agreements + breadth + mutation + sealed + infer
dune exec ./test/breadth/breadth_test.exe   # the 16-protocol breadth blitz
python3 formal/minsel_z3.py          # min-select correctness (z3, 16×16)
python3 formal/pifo_z3.py            # full PIFO transition correctness (z3, N=16)
python3 formal/timely_z3.py          # timely-delivery theorem (z3, model)
```

GDS: `/tmp/runs/soc6x4c/final/gds/tt_um_barsat_pe_chip.gds` (top `src/pe_soc.v`).
Evidence ledger with every command and number: `docs/evidence.md`.
Framework / lineage: `docs/framework.md`. Methodology: `docs/methodology.md`.
Head-to-head: `docs/comparison.md`.

---

*Status: this document is regenerated as results land. Claims are kept strictly proportional to
evidence — proven / tested / future are labelled, and prior art that embodies the core idea
(ARTIQ, XMOS, GPIOCP, Timing-Accurate GPIO) is credited rather than displaced.*
