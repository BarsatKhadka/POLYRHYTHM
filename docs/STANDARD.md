# The Standard — the bar PE-Chip builds toward

> Captured from the reviewer's "standard I would build toward" (do not lose this).
> Goal: be the best protocol-emulator entry in the world, not merely competitive.
> Each item carries a **Status** we keep honest: ✅ done / 🟡 partial / ⬜ not yet.
> The governing discipline: **the complete chip is the source of truth** — emulator-only
> features must never silently become "chip features."

---

## 0. Evidence-level discipline (the meta-rule)

Every advertised feature must have a traceable path:
`User program → compiler/assembler → host loader → real memory interface → sequencer → queue → pins → external peer/checker.`

Record, for each capability, the **highest** evidence level at which it actually works:

| Evidence level | What it establishes |
|---|---|
| Reference interpreter | Intended program behavior |
| Emulator | ISA-level behavior |
| Block RTL | Individual implementation behavior |
| Integrated RTL + memory model | Connected chip behavior |
| Synthesized netlist (GL) sim | Behavior after synthesis |
| Routed implementation + timing | Physical implementation feasibility |
| FPGA / fabricated hardware | Behavior on physical hardware |

**Rule:** do not let emulator-only features be presented as chip features. Track the level explicitly.

---

## 1. Make the complete chip the source of truth

Biggest current weakness: distance between what the *emulator* demonstrates and what the *complete chip* demonstrates. Close it.

**Minimum excellent integrated demonstration** (all through the real chip, no RTL changes between protocols):
1. Load firmware over the documented host connection.
2. Transmit *and* receive meaningful data.
3. Interact with a separately implemented peer.
4. Handle a deliberately injected error.
5. Report the outcome to the host.
6. Stop, reload another protocol, and repeat **without changing RTL**.

**Status:** 🟡 load→run→TX `0x55` works at integrated-RTL level (Track 1, flop memory, `iverilog`); RX, peer interaction, injected-error handling, host-reported outcome, and reload-without-RTL-change are not yet shown at chip level.

---

## 2. Define the architecture precisely enough to attack it

Write one short **authoritative execution specification**. Required decisions:

| Architectural question | Required decision |
|---|---|
| When does execution start? | Initial time, queue priming, first permitted deadline |
| Late appointment? | Explicit error / drop / controlled stop / documented policy |
| Queue full? | Backpressure preserves the pending instruction and its effects |
| Timestamp wrap? | Valid scheduling horizon + comparison rule |
| Equal timestamps? | Atomic multi-pin updates; same-pin conflict rule |
| Synchronous read syncs with what? | Timed entries, armed triggers, pending samples, captured inputs |
| What rebases after a reactive wait? | Precisely which timing reference is rebased |
| Reset / abort? | Pin values, output enables, queues, counters, host-visible state |
| Config change with pending actions? | Snapshot config into events, OR restrict when changes take effect |
| How are external edges observed? | Sync latency, minimum pulse width, capture limits |

Special attention: **config vs pending SHIFT** — if you enqueue a SHIFT then change shift direction / pin mode / sampling before it fires, does the queued action keep its original meaning? Ambiguity here invalidates the decoupling story.
Also define **late-event detection**: a scheduler that only fires when `now == timestamp` needs a deliberate response when an event arrives after that equality passed.
Objective: deterministic, explainable behavior at every boundary.

**Status:** ⬜ no single authoritative execution spec yet (behavior is spread across `docs/architecture.md`); several policies (late event, queue-full backpressure, wrap, equal-timestamp atomicity, config-snapshot) are undecided/undocumented.

---

## 3. Build a demanding core-protocol suite

The core three should feel like usable interfaces.

**UART** — TX and RX (simultaneous if supported); documented widths/parity/stop/polarity; back-to-back frames + long streams; **random** payloads (not just alternating bits); framing/parity/break errors + recovery; baud mismatch + input-phase sweeps; receive-buffer overflow with visible reporting.
*Acceptance:* thousands of randomized frames through integrated RTL, checked against a separate TX/RX model, timing tolerances documented.

**SPI** — all four modes; configurable bit order + length; full-duplex; correct CS setup/hold/inter-transaction; transfers longer than queue depth; input-data changes near timing boundaries; controller first, target as a major extension.
*Acceptance:* separate peer checks both directions + timing; cover first and last bits explicitly.

**I²C** — open-drain + correct SDA/SCL release; reads and writes; address ACK/reject; repeated START; controller ACK/NACK after received bytes; clock stretching at different points/durations; missing-device behavior; stuck-bus detection + recovery policy; Standard + Fast mode within implemented limits. (Arbitration, target mode = advertised only when implemented+tested.)
*Acceptance:* integrated transactions with a peer that varies data, stretches clocks, rejects requests, interrupts sequences.

**Status:** 🟡 UART/SPI/I²C exist at emulator + DSL level with single-vector + fault-injection oracles; clock-stretch and ACK/NACK branch demonstrated. Missing: integrated-RTL randomized stress (thousands of frames), full-duplex, four SPI modes matrix, RX path, overflow/break/stuck-bus reporting, separate-peer co-sim at chip level.

---

## 4. Demonstrate exceptional flexibility (the main judging criterion)

Protocol count alone is a poor substitute for architectural range. Build examples requiring *different mechanisms*:

| Mechanism | Example |
|---|---|
| Precisely scheduled output | Pulse-width signaling |
| Independent incoming timing | UART reception |
| Externally clocked behavior | SPI target |
| Input-dependent continuation | I²C stretch/ACK |
| Simultaneous pin updates | Parallel output / coordinated clock+data |
| Long sustained execution | Transfers far exceeding queue capacity |
| New firmware on unchanged hardware | New interface introduced after hardware freeze |

**Strong extension test:** (1) freeze a hardware revision; (2) someone else picks an interface within stated electrical/throughput limits; (3) implement via the documented programming interface; (4) record what firmware/tool/workaround was needed; (5) demo through integrated RTL or hardware. The question: *does the abstraction survive someone else's requirements?* A hash aids traceability; **independent selection + a working implementation carry the real weight.**

**Status:** 🟡 24 protocols across 6 classes at emulator level; sealed hash-committed held-out protocol done (but self-selected). Missing: mechanism-coverage matrix proven at integrated-RTL level; genuinely independent third-party protocol selection; long-run (beyond queue depth) at chip level.

---

## 5. Choose ONE signature demonstration

A memorable reason judges remember PE-Chip. Finish one to a high standard before starting another.

Preferred: **concurrent, interactive protocols sharing the timing engine** — e.g. UART receives commands while SPI exchanges data and a third pin emits a programmed waveform; one peer occasionally delays; unrelated scheduled activity continues correctly. Tests resource sharing + synchronization far more deeply than separate demos.
**Caveat:** a full-drain synchronization rule may serialize unrelated activity — resolve that architectural question (stream-local sync / ownership / independent timing contexts) before promising concurrency; each option adds area + verification cost.

Other credible signatures:

| Signature | Compelling because | Main challenge |
|---|---|---|
| Capture → infer UART settings → respond | Visually clear adaptation | Robust inference, ambiguous traces |
| Programmable fault injection vs a real device | Immediately useful | Precise control + independent observation |
| Interactive target emulation | Genuine device impersonation | Tight response latency + state |
| Concurrent mixed protocols | Scheduler flexibility | Resource isolation + bounded interference |

**Status:** ⬜ no signature chosen/finished. Concurrency depends on resolving the full-drain rule (§2).

---

## 6. Make verification actively hostile

**Differential testing** — same program + input history through reference model AND RTL; compare pin values + OEs, event timestamps, sampled values, received data, branch outcomes, error status, termination. Define permitted timing relation explicitly. **Avoid both implementations sharing the same scheduling algorithm** (shared encodings OK; shared behavioral mistakes dangerous).

**Boundary tests** — empty/full queues; simultaneous insert+remove; equal timestamps; rollover; min/max delays; multiple actions on one pin; reset during each execution state; abort during transfer; host backpressure; capture overflow; inputs around arming/sync boundaries.

**Metamorphic tests** — pin rename ⇒ waveform rename; start-time shift ⇒ all events shift; slowing a valid schedule preserves payload; adding computation in slack preserves output timing; changing an unrelated protocol doesn't alter an isolated stream.

**Meaningful mutation testing** — inject faults into the *implementation* (not just waveforms): wrong comparison operator; dropped insertion; incorrect queue-full handling; off-by-one branch target; wrong OE polarity; one-cycle SRAM fetch error; incorrect sample selection; rebase at wrong time. Determine which tests catch them. (A corrupted stop bit surviving a decoder = investigate the checker, don't auto-count as equivalent.)

**Status:** 🟡 waveform-level mutation (17/17) + metamorphic-ish single-source checks + lockstep RTL/emulator on appointment stream exist. Missing: RTL *implementation* mutation, boundary-test battery, differential testing with an *independent* scheduling model, full metamorphic suite.

---

## 7. Prove a small set of important properties (quality > tool count)

Prioritize: (1) **queue conservation** — accepted events neither lost nor duplicated; (2) **selection correctness** — next timed event per specified ordering; (3) **execution correctness** — selected event updates intended pins + samples; (4) **backpressure correctness** — stalls preserve state; (5) **reset correctness** — reset establishes known state + specified pin behavior; (6) **conditional timely delivery** — under explicit workload assumptions, required actions execute at intended ticks.

For every proof document: module/model actually proved; parameter values; initial-state assumptions; environment assumptions; bounded vs unbounded; remaining gap to integrated RTL. **Proving a Python model is useful; connecting it to generated RTL is a separate obligation — keep both visible.**

**Status:** 🟡 min-select correctness (2 solvers), full PIFO transition correctness (z3, model mirroring RTL), occupancy bound (k-induction on RTL), RTL≡netlist on `queue_inv`, timely-delivery theorem (z3, model, A1+A2). Missing: queue conservation as a named property; selection/execution correctness tied to *generated RTL* (not just model); backpressure + reset proofs; discharge A2 on RTL.

---

## 8. Measure the operating envelope

| Metric | What to measure |
|---|---|
| Sustained event throughput | Continuous op incl. real instruction-fetch cost |
| Burst capacity | How long the queue absorbs production stalls |
| Input→output latency | Min + worst case under defined conditions |
| Timing resolution | Internal ticks vs external pad timing |
| Concurrent capacity | Supported combinations + interference |
| Capture bandwidth | Max accepted input-event rate |
| Program footprint | Memory for useful workloads |
| Host bandwidth | Program loading + continuous data transfer |
| Implementation cost | Logic, SRAM, routed area, timing — separately |

Publish the **failure boundary** too. Spend area headroom only after identifying the limiting resource (instruction bandwidth, capture buffering, queue capacity, reaction latency, concurrency).

**Status:** ⬜ no published operating-envelope numbers yet (only area/timing from synth/GDS). None of throughput/latency/burst/capture/footprint measured.

---

## 9. Make the toolchain pleasant to use

Provide: clean install path; small readable programming interface; assembler diagnostics with source locations; static checks (invalid pins/operands, conflicting resources); disassembler + readable execution trace; example programs with expected captures; host commands (load/run/stop/reset/status/capture); clear electrical requirements + pin assignments. Static timing analysis as a feature: start conservatively (straight-line regions, instruction demand, deadline-risk flags, report when inconclusive). **A useful rejection message beats an unexplained malfunction.**

**Status:** 🟡 ISA assembler/disassembler + emulator + VCD exist; DSL exists. Missing: source-located diagnostics, static resource checks, host command set, packaged install path, example-with-expected-capture library, firmware static timing analyzer.

---

## 10. Treat submission readiness as engineering

Before submission: run the **required Tiny Tapeout flow + precheck on the exact submitted revision**; check timing-constraint completeness; review unconstrained paths + exceptions; verify SRAM models + macro connections; verify reset + OE behavior; test program reload after power loss / deselection; document clock + external-component assumptions; archive build configs, tool versions, reports; keep **durable copies of artifacts currently under `/tmp`**. Have another person follow the README from a clean environment; record and fix every point they need help.

**Status:** 🟡 local GDS exists; Track-1 flop SoC functions at RTL. Missing: TT GitHub Actions building the *real* design (was pointing at 1×1 stub — fix in progress); precheck on submitted revision; durable artifact archive (RTL still partly in `/tmp`); clean-room README walkthrough.

---

## Durable-artifact note

Several artifacts live under `/tmp` (generated RTL `seq_clean.v`/`pifo_clean.v`, LibreLane configs, GDS run dirs). Item 10 requires durable copies. Generated RTL is now vendored into `src/`. Remaining `/tmp` dependencies must be moved into the repo before submission.
