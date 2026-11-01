# Research landscape — finding PE-Chip's standout, provable, TT-feasible edge

> Cross-disciplinary scout for ideas that make PE-Chip genuinely novel vs. the prior art that
> already embodies "decouple computation from timed pin firing" (ARTIQ RTIO, XMOS timed ports,
> GPIOCP DATE'17, TA-GPIO DAC'20) **and** vs. the Tiny Tapeout field (Chanclon et al.).
> Each idea carries: (a) one-line + reference, (b) mapping onto PE-Chip, (c) TT-feasible & provable?,
> (d) effort/risk, (e) does it differentiate us from ARTIQ/XMOS/GPIOCP/TA-GPIO?
> Written 2026-10-31. Skeptical by design — scope traps are flagged explicitly.

**Headline finding.** The decoupled appointment-queue + time-base is *architecturally* real but *not* a
defensible novelty claim on its own — it is squarely the ARTIQ/XMOS/GPIOCP/TA-GPIO lineage, and the TT
field (Chanclon's deadline register, mrnathanhumphrey's per-lane EDF) occupies the neighbouring space.
The one place where PE-Chip can plant a flag that **none** of the prior art or the field holds is the
**single-source spec that generates a provably-inverse emitter/recognizer pair** ("timing is data,"
made machine-checkable). That is the signature. Everything else is supporting fire. Details below;
ranked shortlist at the end.

---

## A. Hardware PIFOs / discrete-event engines / priority queues

PE-Chip already ships a PIFO (rank = fire-time, N=16, min-select tree, SAT-proven head flag). The
networking literature is the richest source of *scaling and proof* ideas for it, but most are scope
traps at TT scale.

### A1. PIFO lineage framing (PIFO → PIEO → SP-PIFO → BMW-tree → BBQ/UIFO)
- **(a)** Programmable packet schedulers built on a priority queue where items are pushed to a
  rank-ordered position and always dequeued from the head. PIFO (SIGCOMM'16); PIEO adds eligibility
  predicates (Shrivastav, [PIEO 2019](https://engineering.purdue.edu/~vshriva/papers/pieo_2019.pdf));
  SP-PIFO *approximates* PIFO on strict-priority queues ([NSDI'20](https://www.usenix.org/system/files/nsdi25-alcoz.pdf));
  BMW-tree = exact, scalable sorting tree ([BMW-Tree](https://www.researchgate.net/publication/373611623));
  UIFO/BBQ add dynamic reordering ([Exp-PIFO, ACM 2024](https://dl.acm.org/doi/pdf/10.1145/3749217)).
- **(b)** Two transferable mechanisms, not the whole machinery: **(i) PIEO's eligibility predicate**
  maps beautifully onto a reactive-protocol need — "fire the earliest appointment *whose guard/arming
  condition is already satisfied*," i.e. skip a scheduled sample whose edge has not yet arrived without
  disturbing queue order. **(ii) SP-PIFO's rank-to-bank mapping** is a cheap way to grow effective
  depth: a few strict-priority sub-queues keyed by coarse time-bucket, exact within a bucket. This is
  essentially a hardware timing-wheel (see F1) and is the honest way to answer §8 "burst capacity."
- **(c)** TT-feasible only in miniature. A full PIEO (2√N sublist array in SRAM) or BMW-tree (85K
  elements) is absurd at 6×4 — **scope trap**. But *citing* the lineage and importing the *predicate*
  idea at N=16 is free and provable (extend the existing z3 PIFO transition proof with a guard bit).
- **(d)** Low effort for the framing + predicate bit; high/absurd for any exact large-scale queue.
- **(e)** Weak differentiator alone (it is "we used a known networking primitive"), but the framing
  "our scheduler is a synthesizable discrete-event FEL realised as a PIFO" is a *credibility* win and
  is already in `comparison.md`. ARTIQ/XMOS use plain timestamp FIFOs, not a rank-ordered PIFO — so the
  PIFO framing *is* a modest technical distinction from them.

### A2. Future-event-list / calendar / ladder queue vocabulary (discrete-event simulation)
- **(a)** DES maintains a time-sorted future-event list; classic O(1)-ish structures are the
  **calendar queue** and **ladder queue**; FPGA DES accelerators (PDES-A) use a self-sorting hardware
  event queue. ([Calendar queue](https://en.wikipedia.org/wiki/Calendar_queue),
  [PDES-A](http://www.cs.ucr.edu/~nael/pubs/pads17-fpga.pdf), [Ladder queue](https://www.researchgate.net/publication/234787413)).
- **(b)** This is the *right academic lens* for PE-Chip's whole execution model: "a synthesizable
  discrete-event simulator whose FEL is a PIFO and whose wall-clock is the time base." It reframes the
  chip as a known, respectable computational object rather than an ad-hoc gadget.
- **(c)** Pure framing — zero area cost, no new proof obligation. Provable parts already exist.
- **(d)** Trivial effort, zero risk.
- **(e)** Differentiates on *articulation*: ARTIQ calls itself an RTIO event system; naming ours a
  "hardware DES engine with a formally-characterised FEL" is a sharper, more academic claim and ties
  into the provability story.

---

## B. Invertible / bidirectional parsing & verified serializers — THE SIGNATURE ZONE

This is where PE-Chip can be *first in the field*. PE-Chip already generates two artifacts from one
single-source ISA: **firmware (the emitter)** and **an independent decoder (the recognizer)**, and
already claims `decoder ≡ ISA`. The missing, high-value, genuinely novel move is to prove the two are
**inverses**: `recognize ∘ emit = identity` (and ideally non-malleability — each message has a unique
waveform). That is exactly the theorem the verified-parser community has learned to discharge.

### B1. Nail — invertible grammar, parser is the generator's inverse (OSDI'14)  ★ anchor
- **(a)** One grammar with **no semantic actions** yields both a parser and a generator related by a
  *semantic bijection*; "the parser is the generator's inverse." (Bangert & Zeldovich,
  [OSDI'14](https://www.usenix.org/system/files/conference/osdi14/osdi14-paper-bangert.pdf)).
- **(b)** This is *the exact shape of PE-Chip's single-source ISA story*, retold as a theorem. Protocol
  spec (one source) → emitter firmware + recognizer, provably inverse. The Nail discipline ("ban
  semantic actions so inversion is mechanical") is a design rule we can adopt in the ISA/DSL so the
  inverse is *derivable*, not hand-written.
- **(c)** Nail itself is C and unverified (not the proof). But the *property* is TT-feasible to state
  and to check at model level with our existing z3/Python stack. Provable: yes, as a model theorem.
- **(d)** Medium. The intellectual framing is cheap; proving round-trip over *all 24 protocols* is the
  work. Start with the core three.
- **(e)** **Strong.** ARTIQ/XMOS/GPIOCP/TA-GPIO have *no parsing/recognition story at all* — they are
  output-timing engines. An invertible emit/recognize pair is a capability they structurally lack.

### B2. EverParse / Narcissus / RecordFlux — verified round-trip is routine, pick the proof style  ★★ crux
- **(a)** Three mature frameworks that generate parser+serializer from one format spec and **prove
  `parse = inverse of serialize`** (plus safety; EverParse also proves **non-malleability** = unique
  binary representation). EverParse (F*/Z3, [USENIX Sec'19](https://www.usenix.org/system/files/sec19-ramananandro_0.pdf),
  [EverParse3D PLDI'22](https://fstar-lang.org/papers/EverParse3D.pdf)); Narcissus (Coq,
  correct-by-construction decoders/encoders, Delaware et al. 2019); RecordFlux (SPARK, field invariants
  + cross-layer, [arXiv:1910.02146](https://arxiv.org/abs/1910.02146)).
- **(b)** These supply the *vocabulary and the exact theorem statements* to make B1 rigorous:
  - round-trip / correctness: `recognize(emit(msg)) = msg` — maps to "decode the waveform our firmware
    produced and recover the original byte stream / ISA-level intent."
  - **non-malleability** maps to a *genuinely new and compelling* PE-Chip property: **"each logical
    message has exactly one canonical waveform our engine emits"** — a determinism/anti-ambiguity claim
    that is meaningful for a protocol emulator and that *no competitor states*.
  - EverParse's split (verified combinator library `LowParse` + unverified DSL front-end
    `QuackyDucky` outside the TCB) is the right **trust-boundary template**: keep PE-Chip's ISA DSL
    outside the trusted base, verify the generated-artifact relationship.
- **(c)** TT-feasible because the proof is about the *spec-to-artifact relationship*, not new silicon.
  We do not need F*/Coq — our z3 model proofs can state round-trip over the appointment stream for a
  bounded message. Provable: yes (bounded, per-protocol). Full unbounded parametric proof = aspirational.
- **(d)** Medium-high but *scoped*: do round-trip for UART/SPI/I²C as model theorems first; non-
  malleability for those three. Resist porting to F*/Coq (scope trap — huge, and not needed to make the
  claim land).
- **(e)** **Strongest differentiator in this whole document.** This is not in Chanclon, PRISM,
  mrnathanhumphrey, llhtimlam, nor in ARTIQ/XMOS/GPIOCP/TA-GPIO. It converts "single-source ISA" from a
  convenience into a *formally-backed novelty*: **"one spec, provably-inverse emit/recognize, with a
  unique-waveform guarantee."**

### B3. Boomerang lenses / quotient lenses — the *law* set and the "modulo whitespace" escape hatch
- **(a)** A bidirectional language where every program is simultaneously `get` and `put`, with three
  machine-checkable round-trip laws (**GetPut, PutGet, CreateGet**); typing implies the laws
  ([Boomerang POPL'08](https://www.cis.upenn.edu/~bcpierce/papers/boomerang.pdf)). **Quotient lenses**
  relax exact round-trip *modulo an equivalence the programmer controls* (e.g. ignore whitespace)
  ([Quotient Lenses](https://www.cs.cornell.edu/~jnfoster/papers/quotient-lenses.pdf)).
- **(b)** Two gifts. (i) The three laws give us *precise, named properties* to prove instead of a vague
  "they're inverses." (ii) **Quotient lenses solve a real PE-Chip problem**: an emitted waveform and a
  recognized one differ in *inessential timing slack* (idle gaps, sample phase) that must not break
  round-trip. State round-trip **modulo a timing-tolerance equivalence** — this is exactly the quotient-
  lens move and it makes the theorem *true and honest* rather than false-by-jitter.
- **(c)** Framing + proof-statement only; TT-free. Provable: yes, and the quotient framing is what makes
  it provable at all (naive exact round-trip would be false under timing tolerance).
- **(d)** Low-medium: mostly adopting the law vocabulary and defining the equivalence relation carefully.
- **(e)** Strong — same capability gap as B1/B2 vs. the prior art; the quotient-equivalence rigour is a
  differentiator *even against* a naive invertibility claim a competitor might bolt on.

### B4. DataScript / PADS / Hammer / binpac — supporting citations only
- **(a)** Earlier single-spec-for-read-and-write data-description languages; DataScript explicitly
  "allows the same format description for input (parsing) and output (generating)"
  ([DataScript](https://www.researchgate.net/publication/221108676), [PADS](https://pads.cs.tufts.edu/papers/pldi.pdf)).
- **(b)** Prior art to *cite* establishing that single-source emit/recognize is a recognised, valuable
  pattern — strengthens the related-work section; nothing to import mechanically.
- **(c)** n/a (citations). **(d)** trivial. **(e)** context only.

---

## C. Timed automata / schedulability / synchronous languages — the firmware static timing analyzer (STANDARD §8/§9)

STANDARD.md §9 asks for "static timing analysis as a feature … deadline-risk flags." This field makes
that a *certificate*, which is both a §9 feature and a §7 proof.

### C1. Liu-Layland / EDF / response-time analysis + a machine-checkable schedulability certificate
- **(a)** Classical real-time theory: utilisation bounds (RM ≤ ln 2, EDF ≤ 1), critical-instant and
  response-time analysis give exact feasibility; the **Prosa/Coq** line produces *machine-checked*
  schedulability certificates ([generic certified schedulability](https://www.researchgate.net/publication/354880024),
  [Davis & Burns review](https://www-users.york.ac.uk/~rd17/papers/SingleProcessorSchedulingReview.pdf)).
- **(b)** PE-Chip's "no-underrun / timely-delivery" obligation (§7 item 6, currently only a z3 model
  theorem under assumptions A1+A2) *is* a schedulability problem: given firmware's appointment-
  production rate and the queue/time-base service rate, prove every appointment fires by its deadline.
  Recast A1/A2 as a Liu-Layland-style **utilisation test** on instruction-fetch bandwidth vs. event
  demand; emit a **schedulability certificate per firmware** = the §9 static-timing-analysis feature.
- **(c)** TT-feasible (the analyzer is a host-side tool, not silicon). Provable: yes — the tightest,
  most *defensible* version is a bounded response-time check per firmware, not an unbounded theorem.
- **(d)** Medium. The risk is over-reach: a general WCET analyzer is a scope trap. Start with §9's own
  advice — straight-line regions, instruction demand, "inconclusive" when it can't decide.
- **(e)** Partial differentiator. mrnathanhumphrey already has EDF + WCRT + Lean proofs *on a model* —
  so we are **not first** here; we tie/extend by connecting the certificate to *generated firmware* and
  to the no-underrun property, and by shipping it as a usable toolchain rejection message (§9). vs.
  ARTIQ (which detects underflow at *runtime*): a *static, pre-run certificate* is the differentiator —
  "we prove it won't underflow before you run it," not "we trap when it does."

### C2. Synchronous languages + verified compiler (Lustre/Esterel, Vélus, Kind2)
- **(a)** Dataflow synchronous languages with formal semantics; **Vélus** = Coq-verified Lustre→assembly
  compiler ([velus.inria.fr](https://velus.inria.fr/)); **Kind2** = SMT model-checker (BMC/k-induction/
  IC3) for Lustre safety properties ([Kind2](https://github.com/kind2-mc)).
- **(b)** PE-Chip already has "a formally-specified synchronous DSL with `compile ≡ interp` validated
  across protocols." Vélus is the gold-standard *analogy* ("verified compilation of a synchronous
  language") to cite as the bar; Kind2 is a concrete, *usable* engine to check DSL-level safety
  properties (e.g. "no two appointments target the same pin at the same tick") without building our own.
- **(c)** Kind2 is an off-the-shelf tool — TT-irrelevant, low integration cost, provable results.
  Porting the DSL into Lustre to use Vélus end-to-end is a **scope trap** (huge, wrong target — Vélus
  emits assembly, not RTL).
- **(d)** Low if we only borrow Kind2 for DSL property checks; high if we chase full verified compilation.
- **(e)** Modest. Reinforces the "machine-checkable meaning" claim already in `comparison.md` (STIL has
  no formal semantics; no entrant ships a language with machine-checkable meaning). Neutral vs. ARTIQ/XMOS.

### C3. Timed automata + UPPAAL for the execution-spec boundary cases (STANDARD §2)
- **(a)** Timed automata / UPPAAL model real-time systems and verify timing properties; model-checking
  generates boundary test cases ([Testing Real-Time Systems Using UPPAAL](https://uppaal.org/texts/FMT2008.pdf)).
- **(b)** STANDARD §2 lists a dozen *undecided* boundary policies (late event, queue-full backpressure,
  timestamp wrap, equal-timestamp atomicity, config-vs-pending-SHIFT). Model the appointment engine as a
  small timed automaton in UPPAAL, nail every boundary policy as a verified property, and *derive the
  boundary-test battery* (§6) by model-checking false assertions. This directly closes §2's "no single
  authoritative execution spec."
- **(c)** TT-free; UPPAAL is a tool. Provable: yes, on the abstract model (gap to RTL remains, like all
  our model proofs).
- **(d)** Medium. Real value: it *forces* the §2 decisions and produces §6 boundary tests as a byproduct.
- **(e)** Neutral-to-modest. Good engineering, not a headline novelty.

---

## D. Formal hardware verification for tiny designs — closing the model→RTL gap

PE-Chip's recurring honesty caveat (`comparison.md`, STANDARD §7) is that proofs live on *models*, not
*generated RTL*. This field is exactly how to shrink that gap — and it is the single most *credible*
improvement because it attacks our own stated weakness.

### D1. Sequential equivalence checking: model ↔ generated RTL via Yosys `equiv_induct`
- **(a)** Yosys `equiv_simple` (combinational SAT miter) + `equiv_induct` (sequential **k-induction**)
  prove a generated design equals a golden reference for all inputs/states
  ([Yosys/SBY flow](https://arxiv.org/pdf/2512.20823), [SymbiYosys](https://www.isec.tugraz.at/wp-content/uploads/2020/07/yosys.pdf)).
- **(b)** We already did this once (`queue_inv` RTL≡netlist). Generalise: build a reference RTL (or a
  behavioural golden) for the min-select / PIFO / sequencer and run `equiv_induct` so the *model-level*
  correctness proof is *transported to the generated RTL* — turning "proved on a Python model mirroring
  RTL" into "proved on the RTL." This is the exact phrase judges will probe.
- **(c)** Highly TT-feasible (tiny design, open tool, already in our flow). Provable: yes, bounded by
  k-induction with possible manual invariant strengthening.
- **(d)** Medium; the known pain is invariant strengthening for k-induction (PDR/IC3 via **rIC3** as a
  backend auto-generates invariants but is harder to debug — [rIC3](https://www.alphaxiv.org/fr/abs/2502.13605)).
- **(e)** Not a novelty vs. ARTIQ/XMOS (irrelevant to them) — but it is the **highest-credibility**
  move against the *field*: Chanclon has whole-design netlist equivalence already; matching/closing our
  model→RTL gap removes our most-cited weakness and is table stakes for "best in the world."

### D2. Axiomatic→operational→RTL refinement pattern (BMC + IC3/PDR on generated RTL)
- **(a)** Compile a generated model to RTL, synchronously compose with the safety property, discharge
  **both** bounded (BMC) and unbounded (IC3/PDR) proofs via SymbiYosys
  ([arXiv:2208.06733](https://arxiv.org/pdf/2208.06733)).
- **(b)** A template for stating our six §7 properties (conservation, selection, execution,
  backpressure, reset, timely-delivery) as RTL safety properties and discharging them with the engine
  mix we already use (k-induction) plus PDR where induction stalls.
- **(c)** TT-feasible, provable, same toolchain.
- **(d)** Medium; mostly property-authoring effort. The named-but-unproven §7 properties (queue
  *conservation*, backpressure, reset) are the cheapest wins.
- **(e)** Credibility, not novelty. Discharging **A2 on the RTL** (currently assumed) would be a concrete,
  quotable upgrade of the timely-delivery result.

---

## E. Hostile verification — metamorphic / differential / model-based / property-based

STANDARD §6 explicitly wants these; the literature gives us named, citable techniques and one important
*design rule*.

### E1. Differential testing against an *independent* scheduling oracle (DifuzzRTL pattern)
- **(a)** Run the same stimulus through RTL and a golden reference model, compare architectural state
  every step; the standard CPU-verification oracle ([DifuzzRTL](https://lifeasageek.github.io/papers/jaewon-difuzzrtl.pdf),
  [ProcessorFuzz](https://arxiv.org/pdf/2209.01789)).
- **(b)** STANDARD §6 warns: *avoid both implementations sharing the same scheduling algorithm*. The
  DifuzzRTL discipline (RTL vs. an **independently-coded** reference) is exactly the fix for our current
  lockstep (which shares the appointment-stream encoding). Build a second, deliberately different
  scheduler model (e.g. a sorted-list FEL instead of the PIFO) and diff pin/OE/timestamp/sample streams.
- **(c)** TT-free (host-side). Provable? No — it is *testing*, complementary to proofs.
- **(d)** Medium; main cost is writing a genuinely independent reference.
- **(e)** Matches Chanclon's maturity axis (they have mutation + netlist equiv). Closes our §6 gap.

### E2. Property-based / state-machine model testing (QuickCheck/Hypothesis + cocotb)
- **(a)** Generate random command sequences, run against model and DUT, shrink any divergence to a
  minimal failing trace ([QCheck state-machine](https://janmidtgaard.dk/papers/Midtgaard:OCaml20.pdf)).
  Hardcaml is OCaml (QCheck native); cocotb pairs with Hypothesis.
- **(b)** Directly answers STANDARD §3's "thousands of randomized frames … checked against a separate
  TX/RX model." Random protocol transactions as commands; automatic shrinking gives debuggable
  counterexamples — far stronger than our current single-vector oracles.
- **(c)** TT-free, provable? No (testing), but shrinking gives near-proof-quality minimal failures.
- **(d)** Low-medium; Hardcaml/OCaml makes QCheck almost free.
- **(e)** Credibility/robustness. Neutral vs. prior art.

### E3. Metamorphic testing — our strongest *cheap* test idea, and it ties to the signature
- **(a)** Test via relations between inputs and outputs when no oracle exists (slow a valid schedule →
  payload preserved; shift start time → all events shift; rename pin → waveform renames). STANDARD §6
  already lists these; the discipline is well-established and cheap.
- **(b)** Metamorphic relations are *provable as model theorems too* (not just tested), and several are
  really statements about the emit/recognize structure (B2): "adding computation in slack preserves
  output timing" is a non-interference property; "slowing preserves payload" is round-trip-modulo-
  timing (B3 quotient). So metamorphic work doubles as evidence for the signature.
- **(c)** TT-free; some relations provable, all testable.
- **(d)** Low. Highest evidence-per-effort in §6.
- **(e)** Modest alone; valuable as scaffolding under B.

### E4. RTL *implementation* mutation testing (not waveform mutation)
- **(a)** Inject faults into the implementation (wrong comparator, dropped insertion, off-by-one branch,
  wrong OE polarity) and measure which tests catch them ([FuzzWiz](https://arxiv.org/pdf/2410.17732),
  awesome-hardware-fuzzing).
- **(b)** STANDARD §6 explicitly flags that we have waveform mutation (17/17) but **not RTL
  implementation mutation**. This is a named, finite gap; the §6 fault list is already written.
- **(c)** TT-free, provable? No (adequacy metric). **(d)** Low-medium. **(e)** Matches Chanclon's
  mutation axis — closes a gap where they lead.

### E5. Timed conformance testing (tioco / UPPAAL-TRON) for "interact with a separate peer"
- **(a)** ioco/tioco theory + UPPAAL-TRON generate sound conformance tests against a timed-automaton
  spec ([Black-box RT conformance](https://ipa.win.tue.nl/archive/springdays2006/Krichen2.pdf),
  [UPPAAL-TRON](https://uppaal.org/texts/FMT2008.pdf)).
- **(b)** STANDARD §1/§5 want "interact with a separately implemented peer" and "injected error +
  recovery." tioco gives a *principled* peer/checker with timing tolerances formalised, instead of an
  ad-hoc testbench — and the timing-tolerance notion links back to B3's quotient equivalence.
- **(c)** TT-free (tool/methodology). Provable? Sound test generation, not a proof.
- **(d)** Medium. **(e)** Modest; good rigour for the signature demo's peer.

---

## F. Other transferable mechanisms

### F1. Hierarchical / hashed timing wheels (Varghese & Lauck 1987) — depth without area
- **(a)** O(1) timer insert/delete via layered wheels at different granularities
  ([Hashed & Hierarchical Timing Wheels](http://www.cs.columbia.edu/~nahum/w6998/papers/ton97-timing-wheels.pdf)).
- **(b)** The honest, area-cheap way to extend scheduling horizon / burst capacity (§8) beyond a 16-slot
  PIFO: a coarse wheel for far-future appointments that cascades into the exact PIFO near their deadline.
  Converges with SP-PIFO (A1). Answers "queue full / long transfers beyond queue depth" (§3, §4).
- **(c)** TT-feasible in miniature (a 2-level wheel is cheap); provable (bounded cascade correctness via
  k-induction). **(d)** Medium — adds a verification obligation (cascade boundary). **(e)** Modest; it is
  an *efficiency* story. ARTIQ/XMOS use fixed timestamp FIFOs; a wheel+PIFO hybrid is a mild distinction.
- **Scope-trap note:** only pursue if §8 measurements show queue depth is the limiting resource. Don't
  add it speculatively.

### F2. Kleene algebra with tests / NetKAT — decidable protocol/firmware equivalence
- **(a)** KAT = regular expressions + Boolean tests, with a sound/complete axiomatisation and PSPACE
  (GKAT: near-linear) equivalence decision procedure; NetKAT applies it to network programs
  ([KMT](https://arxiv.org/pdf/1707.02894), [GKAT](https://arxiv.org/pdf/2102.08286)).
- **(b)** A *possible* rigorous backbone for "two firmwares / a firmware and its spec implement the same
  protocol": model control flow as GKAT, decide equivalence. Also a candidate algebra for stating
  emit/recognize laws equationally.
- **(c)** Decision procedure is a host tool (TT-free); provable (decidable). **(d)** High — real learning
  curve, and the fit to PE-Chip's timed/data semantics is not obvious (KAT is untimed). **(e)** Would be
  novel, but **likely a scope trap**: the timing dimension is exactly what KAT abstracts away, so it may
  not capture the property that matters. Keep as a cited possibility, not a committed workstream.

### F3. Capture → infer → respond as "online inverse" (control/queueing framing)
- **(a)** We already run capture → GCD baud recovery → decode at non-standard rates (`comparison.md`).
  The honest framing (per our own notes) is *parameter recovery within a known family*, not unknown-
  protocol discovery.
- **(b)** This is the *runtime* face of the B signature: the recognizer, run live, infers emitter
  parameters. Pairing the offline proof (B2 round-trip) with the online demo (STANDARD §5's "capture →
  infer UART settings → respond") is a *single coherent story*: "the same spec that provably inverts
  offline also adapts online." That coherence is itself the standout.
- **(c)** Already running (emulator level); provable part is the offline round-trip. **(d)** Low
  (exists) + the B2 proof effort. **(e)** Strong when fused with B2 — ARTIQ/XMOS/GPIOCP/TA-GPIO have no
  inference/inverse capability at all.

---

## RANKED SHORTLIST — top 5 standout moves

Ranked by (novelty × credibility × TT-feasibility ÷ scope-trap risk), given PE-Chip's stated weaknesses.

1. **Signature: single-source spec ⇒ provably-inverse emit/recognize, with a unique-waveform
   (non-malleability) guarantee.** [B2 + B1 + B3 + F3]
   Prove `recognize ∘ emit = id` **modulo a declared timing-tolerance equivalence** (quotient-lens
   framing) for the core three protocols, plus "each logical message has one canonical waveform." Fuse
   with the live capture→infer→respond demo so the *same spec* is shown inverting offline (proof) and
   online (demo). This is the one claim the entire field and all four prior-art systems structurally
   lack. **Effort medium-high but scoped** (three protocols first). **Scope-trap guard:** do NOT port to
   F*/Coq — state and discharge it in the existing z3/Python model stack; the claim lands without a new
   prover.

2. **Transport the existing model proofs onto the *generated RTL* via Yosys `equiv_induct` (+ rIC3
   PDR), and discharge the named-but-unproven §7 properties (conservation, backpressure, reset) and A2
   on the RTL.** [D1 + D2]
   Highest-credibility move: it directly erases PE-Chip's most-quoted honesty caveat ("proved on a
   model, not the RTL") and matches Chanclon's whole-design-equivalence maturity. Low novelty, high
   necessity for "best in the world."

3. **Firmware schedulability certificate = the §9 static-timing-analysis feature, recast as a
   Liu-Layland/response-time test that also discharges the no-underrun obligation.** [C1]
   Turns the assumed A1/A2 into a *checkable, per-firmware certificate* and a usable toolchain rejection
   message. Differentiator vs. ARTIQ specifically: **static pre-run guarantee** vs. their runtime
   underflow trap. **Scope-trap guard:** bounded/straight-line analysis with explicit "inconclusive," not
   a general WCET engine. Note mrnathanhumphrey already has EDF+WCRT+Lean on a model — tie by connecting
   to generated firmware + no-underrun.

4. **Hostile-verification upgrade: independent-oracle differential testing + RTL implementation
   mutation + property-based random stress with shrinking.** [E1 + E4 + E2]
   Closes the three concrete §6 gaps where Chanclon currently leads (independent scheduling model, RTL
   mutation) and delivers §3's "thousands of randomized frames." Low-medium effort, high evidence yield,
   Hardcaml/OCaml makes QCheck cheap.

5. **Reframe the architecture in the discrete-event-simulation + PIFO/PIEO lineage, and (only if §8
   measurements demand depth) add a 2-level timing-wheel in front of the PIFO.** [A1 + A2 + F1]
   The framing is free credibility; the timing wheel is the honest, area-cheap answer to burst capacity
   — but **gated on measuring that queue depth is the limiting resource first** (§8), else it is a
   scope trap.

### Single best candidate for a signature contribution

**#1 — the provably-inverse, single-source emit/recognize pair with a unique-waveform guarantee
("timing is data," made machine-checkable).**

Justification:
- **Uniquely ours.** It is absent from every prior-art system named in the brief — ARTIQ RTIO, XMOS
  timed ports, GPIOCP, TA-GPIO are all *output-only* timed-pin engines with no recognition, no inverse,
  no spec-level correctness relation — and absent from the entire TT field (Chanclon, PRISM,
  mrnathanhumphrey, llhtimlam do capture or scheduling, not a *proved inverse*). It converts PE-Chip's
  existing single-source ISA from a convenience into a theorem.
- **Grounded, not invented.** EverParse/Narcissus/RecordFlux show round-trip+non-malleability proofs
  are *routine and respected*; Nail gives the design rule (ban semantic actions) that makes inversion
  derivable; Boomerang/quotient lenses give the exact law vocabulary **and** the quotient-equivalence
  that makes the claim *true under timing tolerance* instead of false-by-jitter.
- **TT-feasible and provable without new silicon or a new prover.** The property is about the
  spec→artifact relationship; bounded, per-protocol z3 model theorems are enough to state it credibly.
- **It already has a live face.** The capture→infer→respond path (F3) is the online shadow of the same
  inverse, so the proof and the demo tell one story — memorable, which is precisely what STANDARD §5
  demands of a signature.

**Honest caveats to keep visible (do not over-claim):** (i) the round-trip proof is bounded and
model-level until connected to generated RTL (lean on move #2 to narrow that gap); (ii) non-malleability
holds only relative to the declared timing-tolerance equivalence — state the equivalence explicitly;
(iii) the inverse is *parameter recovery within a known protocol family*, not discovery of unknown
protocols — keep that wording, as our own `comparison.md` already does.

---

## Scope traps flagged (do not pursue)

- **Full-scale exact PIFO/PIEO/BMW-tree/BBQ queues** — built for 30K–85K elements; nonsensical at 6×4. Import the *predicate* and *rank-mapping* ideas only (A1).
- **Porting the signature proof to F*/Coq, or the DSL into Lustre for end-to-end Vélus** — enormous, and Vélus targets assembly not RTL; the claim lands in our existing stack (B2 guard, C2).
- **A general firmware WCET analyzer** — §9 itself says start conservative; unbounded WCET is a research project (C1 guard).
- **KAT/NetKAT equivalence as a committed workstream** — KAT abstracts away time, which is the one dimension that matters here; cite as possibility only (F2).
- **Speculative timing wheel** — only if §8 proves queue depth is the bottleneck (F1 guard).
