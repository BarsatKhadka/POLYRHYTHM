# Why the shared appointment queue? — matched baseline comparison

**Question (the critical missing one):** why build a shared, time-ordered *appointment
queue* instead of giving each programmable context its own small timer? This is a fair
objection (ARTIQ already uses timestamped event lanes). Below is quantitative evidence,
reported honestly — including the axes where the timer baseline **wins**.

All areas: `yosys synth -flatten; dfflibmap; abc; stat` against
`sg13g2_stdcell_typ_1p20V_25C.lib` — the *same* flow as `eval/scaling`. Reproduce:
`source local-flow/env.sh && bash eval/baseline_timers/measure.sh`.

## The two schedulers, matched

- **TEMPO shared scheduler** = `src/pifo.v` — one 16-entry appointment PIFO, 34-bit
  payload, sorted-shift (out-of-order by fire-time), single fire port, shared by all 4
  contexts.
- **Matched per-thread timers** = `eval/baseline_timers/timer_bank.v` — N=4 independent
  timer/compare/output units on a shared time base; each arms **one** pending
  `(fire_time, pin, value)` and fires it when due. No shared queue, no cross-pin reorder
  (PIO-/ARTIQ-timer-lane style). Functionally fair to the queue's job of emitting a timed
  pin change per owned context.

Both sit under the *same* 4 sequencers + 4 per-thread program memories
(`prog_mem` 32×32 = **82,743 µm² each**, ~331k for four) — that cost is **identical in
both architectures**, so the architectural delta is exactly the scheduling fabric.

## Measured

| Metric | Shared queue (TEMPO) | Per-thread timers | Honest verdict |
|---|---|---|---|
| **Scheduling-fabric area** | **125,342 µm²** | **18,594 µm²** | **Timers win 6.7×.** Sharing does **not** save hardware. |
| Whole 4-thread engine | ~440,532 µm² (measured) | ≤ ~333,000 µm² (est: swap PIFO→timers, drop admission logic) | Timers ~24% smaller |
| Max freq / critical path | ~1 compare (sorted-shift insert); closed 50 MHz fast/typ, ~42 MHz all-corner | ~1 compare (`tb − target`) | **Comparable.** Queue logic does not meaningfully hurt the path; the whole-chip critical path (time-base subtract → fire) is common to both. |
| Cross-context timing jitter | bounded **QF = 13 cyc**, proven (single fire port) | **0** (independent units) | **Timers win.** Independent units have zero cross-context blocking. |
| In-flight event capacity | **16 shared** — one busy context can hold up to 16−reserved of lookahead | **4 fixed** (1/context), 0 shareable | **Queue wins.** Deep, shareable lookahead. |
| Out-of-order cross-pin, one program | **yes** — fires global-earliest regardless of pin/context | **no** — each timer fires its own event; no shared order | **Queue wins** — the capability timers structurally lack. |
| Compositional certification | **multicert**: accept/reject N co-scheduled programs vs their tolerances (enabled by the single-port bounded bound) | trivial-but-blind: independent, cannot express a shared schedule | Different *kind* of guarantee |
| Energy per scheduled event | higher (16-way parallel compare-shift per insert/pop) | lower (one compare) | **Timers win** (estimate, ∝ area/switching) |

## Honest bottom line

**The shared appointment queue does NOT win on area, jitter, or energy.** A matched
per-thread timer bank is **6.7× smaller** in the scheduling fabric (≈107k µm², ≈24% of the
whole 4-thread engine), has **zero** cross-context jitter, and lower per-event energy. For a
workload of ≤4 **independent, low-rate periodic** signals within tolerance, the timer bank
is strictly the better choice and we say so.

**The queue earns its place only on capability**, and that is where it should be defended,
not on area:
1. **Depth & sharing** — 16 in-flight future events any one context can draw on (a program
   can race ahead and precompute a whole word's worth of edges), vs exactly **one** pending
   event per timer; under uneven load the shared store is far more efficient (an idle
   context's slots are usable by a busy one, down to the reserved quota).
2. **Out-of-order cross-pin scheduling from one instruction stream** — the PIFO serves a
   single program's events across many pins in true global fire-time order; a timer bank
   requires the program to statically bind events to timers and cannot reorder across them.
3. **Certified compositional timing** — the single fire port's *proven* bounded-blocking
   bound (QF=13, `formal/temporal_isolation_z3.py` + the dynamic adversary proof) is what
   makes `test/multicert` able to **accept or reject** a multiprotocol configuration against
   each protocol's real tolerance. Independent timers compose trivially only because they
   cannot share a schedule at all.

So the defensible claim is **not** "the queue is smaller" (it isn't) but: *for a fixed set of
programmable contexts, the shared deadline queue expresses concurrent workloads a per-context
timer bank cannot — deep shareable lookahead, out-of-order cross-pin ordering, and certified
co-scheduling — at a scheduling-fabric cost of ~107k µm² and a bounded, proven jitter.* If a
workload needs none of those three, use timers.
