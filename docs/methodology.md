# PE-Chip verification methodology

> This is the lane we win. Jane Street scores "novel approaches to design and **verification**
> methodologies," and the serious field (Chanclon above all) has already made verification the
> battleground. We are **simulation-only by choice** — which is a feature, not a handicap, *if*
> the method is airtight: **every claim machine-checked against the silicon description, not
> demonstrated on one lucky board run.**

## The one-sentence thesis

> Chanclon proves a lot about **two artifacts kept in sync by testing** and **re-adjudicates
> timing per program**; PE-Chip proves **fewer, deeper things about one artifact that cannot
> drift by construction**, and proves timing **once, as an unbounded machine invariant on the
> real RTL** — so the absence of a board is a feature: every claim is checked against the
> hardware description itself.

## The four agreements (the proof obligation, stated plainly)

The whole verification effort is to establish that the layers agree:

1. **The language means what its reference interpreter says** — denotational stream semantics ≡
   the OCaml reference interpreter. (Layer 0 generation + the DSL semantics.)
2. **Compilation preserves that meaning under stated timing assumptions** — the DSL→appointments
   compiler is faithful, given the scheduling hypothesis (the EDF/no-underrun condition). (Layer 0/2.)
3. **The hardware implements the ISA correctly** — RTL decoder generated from the same record,
   emulator ≡ RTL (lockstep), RTL ≡ netlist. (Layers 1, 3, 4.)
4. **Execution meets deadlines when the workload satisfies the scheduling condition** — the
   timely-delivery theorem. **Status: NOT yet proven.** Today we have an RTL *occupancy bound*
   (`0≤occ≤DEPTH`, k-induction) and a *model-level* schedulability result (tight) — neither is
   timely-delivery. (Layer 2.)

The six layers below are how each agreement is discharged. Honest status (31 Oct 2026): agreements
0, 1-partial, 3 (decoder + exec co-sim + min-select/PIFO correctness) and 4a/4b (occupancy bound)
are **done with running tests/proofs**; agreements 1 (full semantics↔interpreter), 2 (compilation
correctness, beyond per-protocol testing), and 4 (timely delivery) are **validated-by-testing or
future**, not yet general proofs. `evidence.md` marks each precisely.

## Why this matchup is favorable

The field has two recurring weaknesses, and our thesis targets exactly those two seams:

1. **Golden model and RTL are separate artifacts synced by testing.** Chanclon's co-sim is
   "not proved beyond the decoder"; prasadp uses a Python model by replay; mrnathanhumphrey
   proves on a *Lean model* with the model↔RTL bridge only trace-tested. **We generate both
   decoders from one OCaml value — drift is impossible by construction, same language, no FFI,
   no serialization boundary.**
2. **Timing proofs are hard to get onto the RTL.** Chanclon's deadline theorem *explicitly excludes*
   underflow/overflow; mrnathanhumphrey's no-stall result is on a Lean *model* (model↔RTL
   trace-tested). **We prove an occupancy BOUND unbounded, by k-induction, directly on the generated
   RTL** — honestly weaker than a timely-delivery theorem (which we have not yet proven), but it *is*
   on the real hardware, and the full theorem is the identified next step.

---

## The pyramid — each layer: tool · proves vs tests · effort · why it beats the field

### Layer 0 (base) — Single source of truth, by *generation*
One OCaml `isa` record (opcodes, fields, mnemonics, semantics). Total pure functions build,
from that one value: the assembler, disassembler, cycle-accurate emulator decode, the Hardcaml
RTL decoder, **and the encoding table printed in `architecture.md`**. Because Hardcaml is a
library in the *same* language, the RTL decoder is a fold over the same record — there is no
codegen-to-a-foreign-file step that can rot.
- **Proves by construction:** decode/encode cannot drift between emulator, RTL, assembler, docs.
- **Honest limit (state it):** this guarantees *decode* agreement, not that the *semantics* of
  each executed instruction match between emulator and RTL — that is Layer 4.
- Effort ~1.5 wk. **This is ROADMAP Rule 3 and the keystone of the whole build — nothing
  downstream can be verified until it exists.**

### Layer 1 — Combinational equivalence of the generated decoder
`Hardcaml_verify.Sec.circuits_equivalent`: prove the *generated* RTL decoder ≡ an
independently hand-written reference decoder. **UNSAT re-checked by cake_lpr** (the HOL4-verified
LRAT checker), and SAT models checked against the CNF ourselves.
- **Proves** generation is faithful; converts "generated, trust me" into a published UNSAT.
- **Closes `hardcaml_verify` issue #1** (its solver result is otherwise trusted blindly) — the
  exact hole Chanclon plugged with cake_lpr. We do not cede their crown jewel. Effort ~0.5 wk.

### Layer 2 — Queue timing: occupancy bound (done) → timely-delivery theorem (future)
**What is proven today**, precisely:
- **RTL occupancy bound** — `0 ≤ occ ≤ DEPTH` holds for all time, by k-induction on the Hardcaml
  RTL (`rtl/queue_inv`, yosys `sat -tempinduct`). This rules out counter overflow/underflow. It is
  **not** a no-underrun proof: an always-empty queue satisfies it, so it does **not** by itself show
  an appointment is available when the protocol needs its next action.
- **Model-level schedulability** — in a producer/consumer *model* (`test/sched`), the queue stays
  non-empty-at-due **iff** instr/bit ≤ cyc/bit (shown tight over 144 cases). This is a model, not the
  RTL.

**What is NOT yet proven (the real centerpiece, future work).** The full **timely-delivery /
no-underrun theorem**: *an appointment is always available at each instant the protocol requires a
pin action*, connecting required events → their deadlines → actual pin actions, under explicit
producer and environment assumptions. This needs the hypotheses below wired to a property over
*required events*, not just occupancy. Target tool: SymbiYosys `prove` on sequencer+queue+timebase
with the SRAM blackboxed to a symbolic word.
- **The honest shape of that theorem** (get it right or a reviewer catches it): underrun is
  *not* unconditionally impossible — the sustained-throughput rule (§6a) shows a program *can*
  drain the queue. So the theorem must carry a stated hypothesis: *given the sequencer
  issues an appointment at least every K cycles and the time base consumes at most one per ≥K
  cycles, then at every instant a fire is due the queue head is that fire.* The per-program
  throughput rule then becomes a **linter** (static check that a firmware's instructions-per-bit
  respects K), not a re-proof.
- **Full hypothesis set** *(from an external review — refill rate alone is insufficient)*. The
  assumptions are: queue **capacity** D; **initial fill** F (prologue prefill before the first due
  fire); worst-case **issue interval** K; **consume interval** C; a **burst** bound B (max
  appointments due in a window); and the **simultaneity/reactive** rules (architecture S5 edge
  ordering, S6 full-drain). Guarantee: if `K ≤ C` and `F ≥ B` then `0 ≤ occ ≤ D` for all time and
  `occ > 0` at every due fire. A reactive **stall** (`WAITPIN`) advances `now` for producer *and*
  consumer together — it shifts the whole schedule uniformly and so cannot cause underrun (the
  clock-stretch test shows exactly this: +60 shift, data intact). `test/sched` exercises D, F, K, C
  at the model level; `rtl/queue_inv` proves the `occ ≤ D` half by k-induction on the RTL.
- **Proves unbounded, on the real RTL.** Covers the case Chanclon excluded; removes
  mrnathanhumphrey's model↔RTL gap. Effort ~2 wk (invariant strengthening is the schedule risk —
  **prototype on a toy 4-entry queue in week 3–4 to retire it early**).

### Layer 3 — RTL ≡ hardened netlist (sequential equivalence)
Yosys `equiv_*` / EQY, or an smtbmc `prove` miter. SRAM blackboxed — **identical on both sides,
so it cancels in the miter** (we avoid trusting IHP's behavioral model on this link).
- **Proves** netlist ≡ RTL for all time from reset. Draws with Chanclon's `netlist_equiv`, with
  a *smaller* trusted base. Effort ~1 wk.

### Layer 4 — Lockstep co-simulation (full sequential behavior)
`Hardcaml_step_testbench` monad over `Cyclesim`: step emulator and RTL in lockstep, assert
state + every pin every cycle, driven by `Base_quickcheck` random **well-formed programs** with
shrinking to minimal counterexamples. Bounded sequential equivalence (`bmc` depth N) is the
proven floor beneath the randomized testing.
- **Tested** (deep, randomized) — the honest ceiling for a programmable core with 2 KB SRAM.
  Stronger than replay-only; comparable to Chanclon's cocotb, with better shrinking. Effort ~1.5 wk.

### Layer 5 — External protocol oracle
Emit VCD → `sigrok-cli -I vcd -P <decoder>` (uart/spi/i2c) → assert decoded bytes == **intent,
generated from the same `isa` record.** Run on RTL pins **and** gate-level netlist pins.
- **Tests** protocol-level correctness in CI. Matches Chanclon; edges them by closing the loop
  through the single source of truth and running decoders post-harden. Effort ~1 wk.

### Layer 6 (apex) — Metamorphic properties unique to this architecture
`Base_quickcheck` properties no competitor can even *state*, because none has the capture≡replay
symmetry or the appointment model:
- **Add-instruction-to-loop invariance** — inserting a no-op into a loop body does not change the
  emitted waveform. *This is the metamorphic encoding of "timing is data, not control flow" —
  make it a first-class, headline test.*
- **Capture→replay identity** — a captured waveform, fed back through the edge queue, reproduces
  itself bit-exact (tests the §5 "single arrow" capture/playout format identity).
- **Config-retime invariance** — changing the bitrate config preserves the decoded payload.
- **Transform-bypass transparency** — all stages bypassed ⇒ output == raw shift path.
- Effort ~1 wk. Pure differentiation.

### Layer 2's classical pedigree — name it (EDF + DES)

The *timely-delivery* condition (the future theorem, not the current occupancy bound) is not a
bespoke rule — it is a known correctness condition under two
classical names, which makes it read as rigor, not invention:
- **EDF schedulability** (Liu & Layland, JACM 1973). The PIFO pops the earliest fire-time = EDF
  dispatch; the hypothesis "sequencer issues at least every K cycles" + "consumer takes ≤1 per ≥K"
  is a demand-≤-capacity schedulability test. The runway argument (depth × time-per-appointment) is
  its feasibility margin.
- **DES causality / timestamp-monotone consumption** (Fujimoto). The theorem's companion lemma is
  that `now` is monotonic and events fire in non-decreasing fire-time order — the textbook
  discrete-event-simulation correctness spec. State Layer 2 in these terms and cite them.

### Second verification pillar — timed automata (UPPAAL)

Orthogonal to the Hardcaml/BMC/cake_lpr stack: model sequencer + queue + time base as a small
**network of timed automata** and model-check the timing/safety properties (edge scheduled at T
emerges at T; queue never empty at a due appointment; the sync-drain rule) in **UPPAAL**. It
reasons about dense time and jitter in a way bit-level BMC cannot. **Caveat, stated up front:**
UPPAAL proves a *model*, so it is positioned as the timing-abstraction proof that *complements* the
gate-level BMC (which proves the model is faithfully implemented), never a replacement. Keep the
model minimal (sequencer+queue+timebase, not the whole chip) — a weekend, not a time sink. Effort
~0.5-1 wk. A published UPPAAL model is a concrete artifact for the verification judging axis, and
`tioco` conformance can auto-generate timed test cases.

### Running through every layer — the trust-base ledger
Publish, like Chanclon, an explicit **trusted / proven / tested** table. Our edge: cake_lpr on
*our* UNSATs, and a *smaller* trusted base (single-language generation removes model-sync trust;
blackboxed-cancelling SRAM removes behavioral-SRAM trust on the netlist link).

---

## Schedule reality

Total ≈ **9.5 of the ~11 remaining weeks**, ~1.5 wk slack, Layer 2 the risk.

**Flexibility is the #1 judging axis** ("can the chip be reprogrammed to support protocols it
wasn't designed for?"), so breadth of *reachable* protocols is the whole point — and it is **not**
in tension with method: method is how we *prove* the flexibility is real. The distinction that
matters is that we do not hand-craft dozens of bespoke engines to win a count (Chanclon's game).
Instead:

- **Layer 0 is a protocol factory.** One ISA record → assembler + emulator means each new protocol
  is firmware + a sigrok test, cheap once the spine exists. That is what makes breadth affordable
  solo.
- **Demonstrate a healthy library** spanning genuinely different capabilities, not just a count:
  UART/SPI/I2C (core, airtight) · JTAG/SWD/PS-2/1-Wire/WS2812 (nearly free — clock-followers and
  simple timed) · USB-LS (the transform socket: NRZI + bit-stuff + CRC) · CAN (arbitration via the
  mismatch pseudo-pin). Every firmware runs through the emulator + external oracle.
- **Sealed held-out protocols are the flexibility *proof*:** commit a hash of N protocols we have
  NOT written; write + verify them after RTL freeze. Stronger than a firmware count — a controlled
  demonstration that the chip reaches protocols it was never tuned for, which is exactly the FAQ's
  question.

The chip is, in effect, a **reconfigurable protocol substrate**: the transform pipeline + config
registers + the PIFO scheduler are its "fabric," reprogrammed by firmware with no silicon change —
FPGA-like flexibility, denser per protocol. **The build is the methodology *and* the factory.**

## Open method items
- Confirm installed `hardcaml_verify` (v0.17.x in `_opam/`) `Sec` API + solver list from the
  `.mli`, not the stub README.
- Decide cake_lpr integration now — retrofitting proof-logging into SAT calls late is painful.
- `sby` + SRAM blackbox gotcha: use a native pinned SymbiYosys install with Bitwuzla, not the
  YoWASP wheel (its smtbmc/witness binaries are prefixed and `sby` calls them unprefixed).
