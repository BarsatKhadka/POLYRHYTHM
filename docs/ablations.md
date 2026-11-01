# Ablations — every critical-path element earns its place (checklist G9)

> **Method.** For each key design choice we state (a) **what it is** and where it
> lives (`file:line`), (b) **what breaks** if the choice is removed/reverted —
> named by protocol, proof, or concrete failure, drawn from the real evidence in
> this repo, and (c) **how the break is observable** (which test fails / what
> waveform corruption appears). Several of these ablations are not hypothetical:
> they recreate bugs that were actually found and fixed this project (reactive
> rebase, two-phase fetch, the linear-min-select ripple), and where that is the
> case we cite the fix. Where the break would need a new experiment, we give the
> exact revert + the test to run + the expected failure.
>
> This is the systematic form of G9 (`ROADMAP.md:216`), which until now was
> "each fix is shown to matter ad hoc." Evidence discipline per `docs/evidence.md`:
> no claim stronger than the command behind it.

Ground facts the ablations rely on (`docs/execution_spec.md §0`): a program of 7
verbs runs on the sequencer (`lib/seq/seq.ml`); `SET`/`SHIFT` emit an appointment
`(fire_time, pin, value)` and advance schedule clock `now`; appointments go into a
16-entry time-ordered PIFO (`rtl/pifo.ml`); a free-running time base `tb` plays them
out (`src/pe_soc.v`). Instruction count does not change the waveform — only `delay`
operands and `tb` do.

---

## 1. Due-or-overdue firing `tb >= head_key` (not strict `tb == head_key`)

**(a) What / where.** The fire condition is
`fire = started & head_valid & (tb >= head_key)` (`src/pe_soc.v:90`), with a sticky
host-visible `late` flag raised when `tb > head_key` at fire time
(`src/pe_soc.v:91,108`). The policy and its rationale are `docs/execution_spec.md §2`
(late-event) and `§5` (equal timestamps).

**(b) What breaks if reverted to `tb == head_key`.** Strict equality strands **any
appointment whose key the time base has already passed** — the head's key stays
`< tb` forever and it never fires (`execution_spec §2`: "silently stranded in the
queue"). Two named failure modes, both real:

- **Queue-full / slack-violation drop.** If an appointment is inserted late
  (`ins_key < tb`, i.e. assumption A2 `e[k] ≤ f[k]` of the timely-delivery theorem
  is violated — `formal/timely_z3.py`, `evidence.md` row 4c), strict equality loses
  it permanently. `>=` drains any overdue backlog in key order, one pop per cycle,
  losing nothing — and records the lateness instead of hiding it.
- **Equal-timestamp loss (a named correctness bug).** Only one appointment pops per
  cycle (`rtl/pifo.ml:82`) and `tb` increments every cycle (`src/pe_soc.v:105`). Two
  appointments sharing key `K`: the first fires at `tb==K`; next cycle `tb==K+1`
  while the second still has `head_key==K`. Under strict equality the second **never
  fires** (`execution_spec §5`: "lose all but the first"). This breaks every
  protocol that schedules coincident multi-pin edges — a coordinated clock+data edge,
  a parallel bus (DMX512/Gray-code bus in the `test/breadth` set), SPI's clk and data
  posed at the same tick. `>=` fixes it: the second satisfies `tb >= K` at `tb==K+1`
  and fires one tick late (flagged).

**(c) Observability.** Revert `src/pe_soc.v:90` to `(tb == head_key)` and the
whole-chip load→run→0x55 sim regresses: the reactive/backpressure regression path in
`evidence.md` ("Both chip sims (iverilog + cocotb) still emit UART `0x55`") is the
guard. More directly, the reactive lockstep case in
`dune exec ./test/execsim/execsim.exe` compares **absolute** fire-times across a
`WAITPIN` (see ablation 4); a stranded overdue appointment makes the RTL emit a
truncated edge stream vs the emulator — a dropped edge in the pin0 waveform
(decoded byte wrong, or missing stop bit). The `late` flag going unobservable is
itself the STANDARD §9 regression ("a useful rejection beats an unexplained
malfunction").

---

## 2. Two-phase fetch of the registered program memory

**(a) What / where.** `lib/seq/seq.ml:42` declares `fetch_phase`; `:56-57` toggles it
every cycle and gates decode/execute on phase 1. The comment (`seq.ml:38-41`) records
why: the program memory (`prog_mem`, Track 1 flop array `src/prog_mem_flop.v`, Track 2
IHP 512×32 SRAM macro) has a **1-cycle registered read** — phase 0 presents `pc` to
memory, phase 1 decodes the returned word. `src/pe_soc.v:73-80` wires the registered
`prog_mem` whose `dout` feeds `instr`.

**(b) What breaks if removed.** This is a **real chip-level bug that was found and
fixed** (`evidence.md`, "COMPLETE CHIP" row and the end-to-end section): a
**combinational** fetch of the registered SRAM produced **dead silicon — `0x00`** in
whole-chip sim. The sequencer decoded the memory's *previous/unclocked* output, so no
correct instruction ever executed and no appointment was emitted. Named failure: the
UART `0x55` end-to-end load→run test emits `0x00` instead of `0x55`. Two-phase fetch
is what makes the real registered memory work; crucially the **appointment timing is
unchanged** because the time base, not the fetch rate, governs edge timing
(`seq.ml:40-41`), so correctness is restored without altering any waveform.

**(c) Observability.** The guard is
`iverilog /tmp/seq_clean.v /tmp/pifo_clean.v src/pe_soc.v rtl/sram_behav_sim.v
rtl/pe_soc_tb.v; vvp` — "loads a UART program into the SRAM over the SPI host port,
switches to run mode, and the chip emits UART `0x55`" (`evidence.md`). Revert
`seq.ml:56-57` so execute runs every cycle on the unclocked memory output: `TB_RESULT`
becomes a fail, pin0 decodes `0x00`. `dune exec ./test/execsim/execsim.exe` confirms
the appointment stream is identical **with** the two-phase fetch, so the fix is
timing-neutral (per the evidence note "execsim confirms the appointment stream is
unchanged").

---

## 3. Config binds at enqueue (appointments are immutable snapshots)

**(a) What / where.** `SHIFT` reads `cfg_shiftdir`/`cfg_shiftwidth` and the shift
register, computes the concrete bit **now**, and enqueues that literal `value`
(`lib/emu/emu.ml:82-90`; `lib/seq/seq.ml:74-83` enqueues `lsb shifter` as `q_value`).
`SET` likewise enqueues a literal (`emu.ml:77-81`, `seq.ml:64-71`). The PIFO stores
`(key, pin, value)` with `value` already 0/1/Z (`rtl/pifo.ml:86-87`). `SET cfg`
changes `msb_first`/`width` immediately in program order (`emu.ml:73-76`) but **cannot
reach back into a queued entry**. This is the invariant frozen in
`docs/execution_spec.md §9`: *"configuration binds at enqueue; queued appointments are
immutable snapshots."*

**(b) What breaks if config were late-bound (resolved at fire time instead).** The
decoupling thesis — *"the queue holds the truth"* — would be **false**: a later
`SET_CFG` could retroactively corrupt an in-flight `SHIFT`. Concrete break: schedule
several MSB-first `SHIFT`s of a byte (as SPI-MSB, WS2812, or DShot do), then issue a
`SET cfg` flipping `cfg_shiftdir` to LSB-first before those appointments fire. With
late binding the already-queued bits would re-resolve against the new config and the
emitted waveform would carry a **bit-reversed / wrong-width** payload — the decoded
byte would be wrong for any protocol that reconfigures the shifter mid-stream. Because
config binds at enqueue, the queued bits are immune.

**(c) Observability.** This is proved-by-construction today (no fire-time field
exists), so the ablation is a described experiment: add a fire-time-resolved config
path, then run `dune exec ./test/dsl/dsl_test.exe` (the `compile == interp`
denotational check over UART/SPI/I2C/JTAG/WS2812/1-Wire) — the MSB-first protocols
(SPI-MSB/WS2812) would diverge from their interpretation. The §9 invariant is also "a
candidate for proof (STANDARD §7)"; a z3 snapshot-invariant check would be the formal
guard. Note the related **real** finding (`evidence.md` differential-fuzzing section,
checklist E15): the RTL `SHIFT` currently *ignores* `SET_CFG` entirely (always
LSB-first/width-8), found by `test/fuzz` when 306/3000 programs diverged — logged as
the ISA-v2 gap `ROADMAP.md:93`. That is the dual bug (config not applied); this
ablation is about config not being allowed to apply *retroactively*.

---

## 4. Reactive now-advance across `WAITPIN` (the reactive-rebase fix)

**(a) What / where.** On an unsatisfied `WAITPIN` the sequencer advances schedule time
`now <- now + 1` while stalling `pc` (`lib/seq/seq.ml:98-111`), mirroring the emulator
(`lib/emu/emu.ml:106-110`, `s.now <- s.now + 1`). The `sync_ok = q_empty` gate
(`seq.ml:52,106`) guarantees the time base `tb` has caught up before ticking, so `now`
and `tb` advance in lockstep through the wait. Policy: `docs/execution_spec.md §7`.

**(b) What breaks if removed.** This is a **bug the execution spec found and the repo
fixed** (`evidence.md`, "Reactive-rebase" section). Without the now-advance the RTL
**froze `now` during the wait** while the free-running `tb` kept counting
(`src/pe_soc.v:105`). So after a long reactive stall the next `SET` was enqueued with
`ins_key = now` (unchanged, in the past) while `tb` had run far beyond it → `ins_key <
tb`, a late appointment that — under firing ablation 1 — **never fires** and is
stranded. Named failures: every reactive/clock-stretch protocol breaks at chip level —
the I²C **clock-stretch** case (schedule re-timed by `+60` cycles, `evidence.md`
reactive-core section) and the **ACK-branch** case, and any `WAITPIN`-gated protocol
(the SPI-slave recognizer in `test/recognize`). The emulator and RTL would disagree on
**absolute** fire-time across the wait.

**(c) Observability.** The regression test is the reactive lockstep case added to
`dune exec ./test/execsim/execsim.exe` that compares **absolute** fire-times (not just
deltas) across a `WAITPIN` — RTL must equal emulator (`evidence.md`:
"reactive lockstep case comparing ABSOLUTE fire-times … RTL = emulator"). Revert
`seq.ml:109` (drop `now <-- now.value +:. 1`, leaving only `stalled <-- vdd`) and that
case fails: the post-wait appointment's RTL key lags the emulator's by the wait
duration, and in the chip it is stranded (no edge). Waveform corruption: the post-wait
portion of the pin stream is missing entirely.

---

## 5. Queue backpressure `q_ready <- free_found` (not tying `q_ready` high)

**(a) What / where.** `src/pe_soc.v:62` wires the sequencer's `q_ready` to the PIFO's
`free_found` (and `q_empty` to `~any_valid`). On `~q_ready` the sequencer asserts
`stalled` and does **not** advance `pc`, `now`, or the shifter — it preserves the
pending instruction (`lib/seq/seq.ml:64,72` for `SET`; `:74,83` for `SHIFT`). Policy:
`docs/execution_spec.md §3`.

**(b) What breaks if `q_ready` is tied high.** The sequencer believes every insert
succeeds; on a full queue the PIFO's insert is **silently dropped**
(`rtl/pifo.ml:84-88`, write only `if free_found`), so appointments are lost with no
signal — a silent-data-loss path (`execution_spec §3`). The no-loss property is
**proven only with backpressure**: `formal/backpressure_z3.py`
(`evidence.md`/`ROADMAP.md:89` A5) proves, unbounded by one-step induction, **no loss
(commit == enqueue, stall-not-drop), no duplication, no reordering, occupancy ∈ [0,N]
with refusal exactly at full**, plus a non-vacuity negative control. Tie `q_ready`
high and that theorem's premise is gone — the proof no longer describes the RTL, and
any stream that transiently fills 16 slots (a dense multi-pin burst) drops edges.

**(c) Observability.** `python3 formal/backpressure_z3.py` is the formal guard: with
`q_ready` constant-1 the stall-not-drop obligation becomes falsifiable (the model
would exhibit an enqueue that is neither committed nor stalled). At RTL level, revert
`src/pe_soc.v:62` to `.q_ready(1'b1)` and run a program that enqueues >16 pending
appointments before any fires: the dropped appointments produce missing edges vs the
emulator in `dune exec ./test/execsim/execsim.exe` / `test/fuzz`. The intended
companion is an `overflow`/high-water telemetry flag (A13, `ROADMAP.md:89,98`).

---

## 6. Balanced-tree min-select (not the linear fold)

**(a) What / where.** The PIFO head is the minimum valid key, reduced as a **balanced
tree** of `combine` comparators (depth `log2 16 = 4`), `rtl/pifo.ml:41-57`. The comment
(`pifo.ml:37-40`) states the reason explicitly.

**(b) What breaks if reverted to the linear chain.** This is a **real timing bug caught
by STA and fixed** (`pifo.ml:38-40`; `evidence.md` Tiny-Tapeout section: "OpenSTA
caught a linear-min-select ripple (−4.9 ns, missed 50 MHz); rebuilt as a balanced tree
→ +10.6 ns"). The linear fold synthesised to a ~23 ns ripple-comparator chain that
**misses the 50 MHz (20 ns) clock** — the design does not close timing, so there is no
valid GDS and no silicon-feasible chip at all. The tree closes with **+10.6 ns slack**
(PIFO block) / **+11.97 ns** integrated core. Nothing functionally breaks in a
zero-delay sim; the break is **timing-closure failure** — a negative setup slack on
the head-key path.

**(c) Observability.** The guard is OpenSTA on the synthesized PIFO/core
(`yosys synth` + `OpenSTA`, `evidence.md` feasibility table; `docs/metrics.md`). Revert
`pifo.ml:46-55` to a linear `List.fold_left combine` and re-run synthesis+STA: the
worst setup slack on the `head_key` comparator path goes negative (~−4.9 ns reported),
failing the 50 MHz corner — and `tt-gds-action` / LibreLane routing (`ROADMAP.md`
F1/F3) rejects it. Functional tests (`execsim`, chip sim) still pass since they are
untimed, which is exactly why this needs the STA guard, not a logic test.

---

## 7. PIFO (time-ordered priority queue) vs a plain FIFO

**(a) What / where.** The appointment queue is a **PIFO** keyed on absolute fire-time:
insert fills the first free slot, pop returns the earliest fire-time via the
min-select (`rtl/pifo.ml:1-9,41-58,66-76`). It is the headline novel block — "it turns
the FIFO into a time-ordered scheduler (out-of-order insert, multi-channel merge)"
(`pifo.ml:4-5`). `ROADMAP.md:302` keeps a plain FIFO only as the proven *fallback*.

**(b) What breaks with a plain FIFO.** A FIFO pops in **insertion order**, not
fire-time order. The moment a program interleaves appointments for different pins that
are *not* already emitted in time order — any **out-of-order multi-pin schedule** — a
FIFO plays them out in the wrong sequence, corrupting the waveform. Named cases: the
multi-pin / mixed program in `dune exec ./test/execsim/execsim.exe` (UART + a
multi-pin, 0/1/Z, looped program), coordinated clock+data (SPI), and any
"multi-channel merge" (`pifo.ml:5`) where two streams' edges must interleave by time.
The whole value proposition vs RP2040 PIO is "out-of-order time-ordered scheduling of
many pins from one program" (`docs/pio_baseline.md`, `ROADMAP.md:214` G7) — a FIFO
cannot do it. Also, the min-select correctness proofs that anchor Layer 3
(`formal/pifo_z3.py`, `formal/minsel_z3.py`: "head = min valid key, pop removes exactly
the min slot") describe the PIFO, not a FIFO; swapping in a FIFO voids them.

**(c) Observability.** Replace the min-select head (`pifo.ml:45-58`) with a FIFO
read-pointer head and run `dune exec ./test/execsim/execsim.exe`: the mixed/multi-pin
program's appointment stream no longer matches the emulator (which emits in time
order), and `dune exec ./test/fuzz/fuzz_test.exe` — 8,000 programs, currently 0
mismatches (`evidence.md` E15) — would diverge on any program whose `delay` operands
make fire-time order differ from issue order. `python3 formal/pifo_z3.py` /
`formal/minsel_z3.py` fail outright (the FIFO head is not the min key).

---

## 8. (Supporting) Priming: `tb=0` latched to the first valid head

**(a) What / where.** `started` is 0 until the queue first presents a valid head, then
latches and `tb` is reset to 0 that cycle; thereafter `tb` increments every cycle
(`src/pe_soc.v:104-105`, `docs/execution_spec.md §1`). This absorbs the sequencer's
fetch/insert latency so `tb==0` aligns to the moment the first appointment is
available.

**(b) What breaks if removed (free-run `tb` from reset).** The first `SET/SHIFT` is
inserted with `now==0` (`seq.ml:36` reset value) → `head_key==0`. If `tb` free-ran
from reset it would already be `> 0` by the time the two-phase fetch + PIFO insert
latency delivered that head, so the very first appointment is **overdue on arrival**.
Under strict equality (ablation 1) it is lost — no first edge. Even with `>=` it fires
immediately but **late**, and every subsequent edge inherits a fixed skew, so the
decoded UART byte is mistimed. Priming is what makes "first permitted deadline = 0"
hold (`execution_spec §1`).

**(c) Observability.** The UART `0x55` load→run test (`test/test.py`, `rtl/pe_soc_tb.v`)
and the integrated-core test (`rtl/pe_top_tb.v`, which adds the matching "priming that
aligns t=0 with the first appointment and absorbs the one-cycle PIFO insert latency",
`evidence.md`) are the guards. Remove the `started` latch so `tb` counts from reset:
pin0's first edge arrives late and the independent UART receiver decodes the wrong byte
(or sets `late`).

---

## Summary — every element in the critical path is load-bearing

Walk the path an appointment takes and each stage is justified by a named break:
the **two-phase fetch** is the only thing that reads the registered program memory
correctly (without it the chip is dead silicon, `0x00`); **config-binds-at-enqueue**
is what lets the queue "hold the truth," so a later `SET_CFG` cannot corrupt an
in-flight `SHIFT`; the **PIFO** (not a FIFO) is what allows out-of-order, time-ordered,
multi-pin scheduling and carries the min-select correctness proofs; its **balanced-tree
min-select** is the only version that closes 50 MHz timing (the linear fold rippled to
−4.9 ns and produced no GDS); **backpressure** (`q_ready ← free_found`) is the premise
that makes the unbounded no-loss proof true of the RTL; **priming** aligns `tb=0` to
the first head so the opening edge is on time; **reactive now-advance across WAITPIN**
keeps schedule time and the time base in lockstep so post-wait appointments are not
stranded in the past; and **due-or-overdue firing** (`tb >= head_key` + `late` flag)
is the one comparator that stops any overdue or equal-timestamp appointment from being
silently lost. Remove any one and a specific, testable failure follows — a dropped
edge, a corrupted byte, a failed proof, or a missed timing corner. Three of these
(two-phase fetch, reactive rebase, the min-select ripple) are not thought experiments:
they are bugs this project actually hit and fixed, each now held down by a regression
command in `docs/evidence.md`. The critical path contains no decoration.
