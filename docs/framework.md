# PE-Chip as a framework

> **The reframe (31 Oct 2026).** PE-Chip is not "a chip with an assembler." It is a **framework**:q
> a protocol-description *language* over a discrete-event substrate, with a verification stack
> spanning software, RTL, and physical implementation — and (backward) the same substrate capturing
> a bus so the toolchain can recover its parameters. Drawn from a lit-review pass (synchronous
> languages, discrete-event simulation, real-time scheduling, timed automata, ATE pattern languages).
> The silicon stays small; the design effort moves up into the language + verification.
>
> **Claim discipline (what is *proven* vs *tested* vs *future*).** *Proven:* min-select / full-PIFO
> transition correctness (SAT + z3), decoder≡ISA, RTL occupancy bound (k-induction), RTL≡emulator exec
> co-sim, whole-chip 6×4 GDS sign-off. *Tested (not a general proof):* `compile p == interp p` across
> the implemented protocols; the sealed held-out protocol. *Future (do not claim as done):* a general
> compilation-correctness proof; the timely-delivery (no-underrun) theorem; unfamiliar-protocol
> discovery. This doc describes the architecture and the plan; `evidence.md` is the source of truth
> for what is actually established.

## The one-line thesis

**PE-Chip is a synthesizable discrete-event / time-triggered protocol engine, programmed by a
tiny synchronous-dataflow language whose protocols *residualize* into a fire-time-ranked event
queue — logical-tick semantics preserved, but time itself becomes a first-class data value placed
in the queue rather than a cycle-by-cycle circuit.** The same substrate runs backward: it captures a bus,
and the toolchain **recovers protocol parameters** (bit period / mode / framing) **within a known
family** (UART/SPI/I2C shown) — *not* yet unfamiliar-protocol discovery.

---

## The stack

```
   ┌──────────────────────────────────────────────────────────────┐
   │ LANGUAGE   a tiny synchronous-dataflow DSL (Lustre subset,     │
   │            ~6-8 constructs) with a written denotational        │
   │            stream semantics.  Protocols are *declared*.        │
   │            Nail-style: one description → TX and RX.            │
   └───────────────────────────┬──────────────────────────────────┘
                 compile / "residualize"  (static unroll to events)
   ┌───────────────────────────▼──────────────────────────────────┐
   │ SUBSTRATE  the proven spine: a hardware discrete-event        │
   │            scheduler.  (fire-time, pin, value) appointments   │
   │            in a PIFO future-event list; one free-running time │
   │            base; the 7-verb horizontal-microcode ISA is the   │
   │            compile target; transform pipeline on the shift    │
   │            path.  (docs/architecture.md — FROZEN.)            │
   └───────────────────────────┬──────────────────────────────────┘
                 observe (capture FIFO timestamps every edge)
   ┌───────────────────────────▼──────────────────────────────────┐
   │ INVERSE    capture → infer.  Toolchain recovers bit clock /   │
   │            framing / encoding from edge traces and emits a    │
   │            DSL description → "point it at a bus, it joins."    │
   │            [PENDING the protocol-inference lit review.]       │
   └──────────────────────────────────────────────────────────────┘

   PROOF (runs through all layers): single-source generation · decoder
   equivalence · RTL occupancy bound (done) + timely-delivery theorem (future) ·
   netlist equivalence · lockstep co-sim · timed-automaton
   (UPPAAL) conformance · metamorphic properties.  (docs/methodology.md.)
```

---

## 1. The substrate is the genuine core novelty — sharpened, not replaced

Both lit-review passes reached the same verdict: **the discrete-event spine is the real novelty;
the exotic reframings (neuromorphic AER, SDR) are traps.** The move is to state the spine more
sharply and more citeably:

> PE-Chip is a **synthesizable discrete-event simulation (DES) kernel specialized to wire
> protocols.** The future-event list is the PIFO; the single sequencer is the one logical process
> (so there is no rollback / Time-Warp, which is *why* a 16-entry register array suffices and is
> exhaustively provable); `(fire-time, pin, value)` is an event record; "fire when the time-tag
> arrives, tie-break by insertion order" is textbook event-ordered DES / Verilog delta-cycle.

**Load-bearing prior art — ARCADES (ACM ICS 2025), PDES-A (PADS 2017):** published *synthesizable*
DES accelerators whose event queue is "a systolic array of registers into which entries propagate
one position per cycle until they reach their sorted slot" — i.e. exactly the register-array PIFO
we plan (architecture.md S5/S10a). This converts "a known-good architecture at a new scale" into
**"a recognized hardware DES primitive, aimed at a domain nobody has targeted."**

### Two cross-field adoptions — both zero-area, both verification-positive

- **Framing: Kopetz's Time-Triggered Architecture.** The TT/ET duality *is* our polymorphic
  trigger — master protocols are **time-triggered** appointments (`after Δt`), slave/clock-follower
  protocols are **event-triggered** (`on edge of pin P`). Kopetz's determinism / replica-determinism
  argument *is* "timing is data, not control flow." 30 years of safety-critical pedigree; a
  real-time reviewer respects it; it upgrades a feature we already shipped rather than bolting on a
  new one. It even names our known limitation in the field's own terms: a *fast* clock-follower is
  an event-triggered action whose response latency cannot be met.
- **Mechanism: a small timed-automaton / UPPAAL model** of sequencer + queue + time base — a second
  verification pillar reasoning about dense time and jitter in a way gate-level BMC does not.
  Positioned as the timing-abstraction proof that *complements* the Hardcaml/BMC work (which proves
  the model is faithfully implemented), never a replacement. Keep the model small.

### Real-time scheduling pedigree for the headline theorem

Our PIFO keyed on earliest fire-time *is* **EDF dispatch** (earliest fire-time = earliest deadline;
Liu & Layland, JACM 1973), and the sustained-throughput rule (architecture.md S6a:
instructions/bit ≤ cycles/bit) *is* an **EDF schedulability test**. So the **timely-delivery theorem**
(methodology Layer 2 — *future work, not yet proven*; today we have only the RTL occupancy bound and
a model-level schedulability result) has a classical name — a schedulability condition, not a rule of
thumb — which is why it's a well-posed next proof rather than a vague goal.

---

## 2. The language layer — the standout, *only* as a tiny subset

The lit review found that "a language where timing is data" is **not itself novel** — ATE already
has STIL (IEEE 1450), WGL, TDL for "describe a protocol as timed pin events." But **STIL is defined
in informal prose, has no machine-checkable formal semantics, and is an offline interchange format,
not an on-chip executable substrate.** That is precisely the gap our novelty fills.

**The DSL: a deliberately tiny single-base-clock synchronous-dataflow subset** (Lustre lineage —
Halbwachs/Caspi; the family with a *certified*-compilation track record: SCADE/KCG under DO-178C,
Vélus verified in Coq). Roughly 6-8 constructs: stream variable, `pre` / `->` (delay / init), one
level of `when` (sub-clock), pointwise ops, and an `emit(delta_t, pin, value)` primitive. Front-end
in OCaml, compiling to the 7-verb ISA. **Explicitly excluded as traps:** full Esterel/Lustre
compilers, cyclic/constructive circuit solving, the full clock lattice, FRP-as-runtime, a
Vélus-scale verified compiler.

**Why it is the standout, not decoration:**
- **Flexibility becomes a *property*, not a demo.** Today "we support CAN" means "we hand-wrote CAN."
  With the DSL, protocols are *declared*, and the **clock calculus** proves multi-protocol
  composition is non-interfering on the shared pin/queue resource. That is a composition story no
  assembler-based entrant can state — a direct answer to the #1 judging criterion.
- **It earns a verification claim no assembler can.** The subset has a **denotational stream
  semantics you can write on paper** (Kahn-style: each stream is a function from tick index to
  value). Compilation becomes a theorem: *the event stream the hardware plays equals the stream the
  semantics prescribes.* A lightweight OCaml reference interpreter, proven to agree with the
  Hardcaml RTL on randomized traces, is far stronger than any assembler design's story.

**Supporting disciplines that fold into the language (cheap, formal payoff):**
- **Nail-style bidirectional grammar** (Bangert & Zeldovich, OSDI 2014): *one* protocol description
  yields the TX appointment program **and** the RX recognizer, with the round-trip
  `parse ∘ generate = id` as a free, machine-checkable property. Our transform stages (CRC,
  bit-stuff, NRZI, Manchester) are already paired encode/decode, so this fits.
- **Synchronous Data Flow (Lee & Messerschmitt, 1987)** for the transform pipeline: model the fixed
  bypassable chain as an SDF graph to get compile-time **bounded-buffer and deadlock-freedom**
  proofs for the one subsystem most likely to have a resource bug. (We *model* it as SDF for the
  proofs; we do not build an SDF compiler. And Lustre *is* a synchronous dataflow language, so this
  unifies with the DSL rather than competing.)
- **One-hot NFA recognizers** (Sidhu & Prasanna, FCCM 2001) for the RX/slave side: a protocol is a
  formal language; recognition is an automaton over the sampled pin stream. Small and TT-friendly.

---

## 3. The inverse direction — observe and recover parameters

The chip already has the two hardware primitives that matter — the **timestamped edge-capture FIFO**
(observe) and the **(delta_t, pin, value) replay queue** (participate) — so it is a bidirectional
front-end, and the analysis lives in the OCaml host toolchain (keeping the 6x4 die a faithful
capture-and-replay engine).

> **What's demonstrated (running):** capture a line of a **known protocol family** (UART/SPI/I2C) and
> the toolchain **recovers its parameters** — bit period / mode / framing — then decodes the traffic;
> `test/infer` recovers non-standard UART bit periods and decodes. **What is NOT yet demonstrated (do
> not claim):** identifying an *unfamiliar* protocol from scratch and autonomously joining its
> conversation — that is grammatical/automata inference and remains future work (the capture FIFO is
> the right substrate for it). Scopes/sigrok/TraceKit do parameter recovery in software behind manual
> steps; the modest, honest novelty here is doing the capture+replay on a small open ASIC.

The capability ladder, graded by the scout:

1. **Clock / baud recovery from edge intervals — the solid core, build first.** GCD of inter-edge
   intervals (or "the slowest bit-period that makes every run-length an integer wins"), then snap to
   a standard rate; histogram clustering also exposes SPI clock period and I2C START/STOP. A few
   lines of OCaml over the captured timestamps. *Optional flourish:* a tiny on-chip min-interval
   counter (~tens of cells, negligible vs the 6,392 um2 sequencer) for a live "locked onto 115200"
   readout. **Standout-and-feasible.** (sigrok ISO-7816 auto-baud; MCU auto-baud prior art.)
2. **Bus-type classification + bounded framing/address inference — "it decoded it."** 2-wire
   clock+data with START/STOP ⇒ I2C; free clock + CS ⇒ SPI; no clock ⇒ UART. Then a *bounded* search
   over framing (data-bit count, parity presence/polarity, stop bits, LSB/MSB, idle polarity) scored
   by which yields consistent low-entropy decodes, recovering the I2C address/R-W or SPI mode. A
   small, finite search — **not** the full Netzob/Discoverer alignment pipeline (that is a trap).
3. **Auto-generate the replay program — the payoff.** Emit a valid frame on the inferred bus as a
   DSL description → compiled to appointments → the chip participates and the real peer answers.
4. **Stretch encore (optional, never critical path): grammar of the conversation.** With a supplied
   symbol alphabet from steps 1-3, passive **RPNI/ALERGIA** (or active **L\***, using the chip as the
   membership-query hardware adapter against a live peer) recovers request/response *ordering* — a
   learned Mealy machine that doubles as a conformance reference model. **de la Higuera's
   grammatical inference** is the formal vocabulary to cite; full on-chip automata learning is the
   trap to avoid.

**Verification:** every stage is cleanly gradeable — feed synthetic traces at known baud/framing
(incl. non-standard rates and ±jitter), assert the recovered parameters within tolerance; a
confusion matrix over framing combinations. This is a property suite, not a demo reel.

**Pitch discipline:** lead with the concrete timing+framing core (real, demoable, novel-in-silicon);
offer grammar-learning as "and it can even infer the conversation's structure." Pitched as "on-chip
protocol learning via L\*" it becomes a trap we can't finish; pitched as "measure an unknown bus and
synthesize the firmware to join it," it is THE flexibility differentiator — reprogrammable to unseen
protocols, demonstrated by *learning one live*.

**Status: running code, not spec.** `test/infer` captures an unknown UART line, recovers the bit
period by GCD of inter-transition intervals, and decodes the payload — verified at non-standard
periods (373, 211) to prove it is inferred, not hard-coded. See `docs/evidence.md`.

---

## 4. What is novel, and what is honestly not

| claim | status |
|---|---|
| "timing is data" as a language concept | **not novel** — ATE's STIL/WGL/TDL have it (cite as prior art + foil) |
| a hardware discrete-event scheduler / systolic-register event queue | **known primitive** (ARCADES/PDES-A) — we apply it to a new domain |
| TT/ET duality, EDF dispatch, timed automata | **mature formalisms** — we adopt their vocabulary and proofs |
| **a synchronous program residualized onto a DES appointment substrate, with machine-checkable denotational semantics, on open silicon** | **novel** — no prior instance found |
| **flexibility as a *proven composition property* via the clock calculus** | **novel** for this class of chip |
| **one declarative description → TX + RX + a checked round-trip, on a timing substrate** | **fresh** |
| neuromorphic AER framing · SDR flowgraph framing · on-chip automata learning | **traps / out of scope** (rejected or future work) |

## 5. Scope discipline (so it ships)

The honest counter-verdict from both scouts: the appointment-ISA spine is *already* the novel core;
a *large* language layer is over-reach that jeopardizes tapeout. Therefore the language is a **thin,
formally-grounded front-end over the frozen spine**, not a second chip. **Cut order if week-6
reality bites:** cut DSL breadth first; keep the timed-automaton verification layer (it delivers the
most judge-facing credibility per hour and stands on its own even over the bare ISA); the substrate
and its occupancy/timely-delivery work are never cut — they are the core.

## 6. How this answers the judging criteria

- **Flexibility / reprogrammable to unseen protocols (the #1 axis):** a *language* + proven
  composition + (inverse) inference, not a fixed menu. Sealed held-out protocols prove it.
- **Novel design:** a synthesizable DES/time-triggered engine programmed by a synchronous language
  residualized to a fire-time event queue — named, citeable, and unprecedented in this combination.
- **Novel verification:** stacked machine-checkable guarantees — denotational semantics + decoder
  equivalence (cake_lpr) + EDF/DES timely-delivery theorem (future) + netlist equivalence + UPPAAL timed
  conformance + metamorphic properties — with an explicit, smaller trusted base than the field's
  benchmark.

### Citations
Synchronous languages: Halbwachs et al. "LUSTRE" (Proc. IEEE 1991); Berry "Constructive Semantics of
Esterel"; Benveniste et al. "12 years later"; Vélus (verified Lustre, Coq); SCADE/KCG (DO-178C).
DES: Fujimoto (FEL/PDES, CACM 1990); ARCADES (ACM ICS 2025); PDES-A (PADS 2017); Brown calendar
queue 1988. Real-time: Kopetz TTA (1991/1997); Liu & Layland EDF (JACM 1973). Timed verification:
Alur & Dill "Timed Automata" (TCS 1994); UPPAAL; MTL/STL (Maler & Nickovic). Formats: Nail (Bangert
& Zeldovich, OSDI 2014); STIL (IEEE 1450) as prior-art foil. Dataflow: Lee & Messerschmitt SDF
(1987). Automata-to-HW: Sidhu & Prasanna (FCCM 2001).
