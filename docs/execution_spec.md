# PE-Chip Execution Specification (authoritative)

> STANDARD.md §2. The goal of this document is to make PE-Chip's timed-execution
> semantics precise enough to *attack*. Every clause states what the implementation
> **currently does** with `file:line` evidence, labels it **IMPLEMENTED** or
> **UNDECIDED**, and — where undecided or buggy — gives a **RECOMMENDED** decision
> and the minimal change to realize it. Claims are proportional to evidence
> (`docs/evidence.md` discipline): this describes code as written today, not an
> aspiration.

## 0. Model in one paragraph

A program of 7 verbs (`lib/isa/isa.ml:17`) runs on a sequencer
(`lib/seq/seq.ml`). Control verbs (`LOAD/SETC/BRNZ/BRPIN/WAITPIN`) do **not**
advance time; edge verbs (`SET/SHIFT`) emit an *appointment* `(fire_time, pin,
value)` and advance a schedule clock `now` by the instruction's `delay`
(`lib/emu/emu.ml:77-90`, `lib/seq/seq.ml:61-83`). Appointments are inserted into a
16-entry time-ordered priority queue (PIFO, `rtl/pifo.ml:14`). A free-running time
base `tb` plays them out: when `tb == head_key` the earliest appointment pops and
drives its pin (`src/pe_soc.v:82,97`). "Timing is data": instruction count does not
change the waveform; only `delay` operands and the time base do.

Key representation facts: `now` and PIFO keys are **16-bit** (`lib/seq/seq.ml:36`,
`rtl/pifo.ml:15`); `tb` is 16-bit (`src/pe_soc.v:81`); the appointment key written to
the queue is `seq_now` sampled **the cycle `q_write` is asserted**, i.e. the value
of `now` *before* it is incremented by `delay` — so a key is the appointment's
absolute fire-time (`lib/seq/seq.ml:70-71` registered increment vs combinational
`q_write`; `src/pe_soc.v:75` `ins_key = seq_now`).

---

## 1. Execution start / priming — IMPLEMENTED (documented), one latent assumption

- `run=1` releases the sequencer (`seq_clear = reset | ~run`, `src/pe_soc.v:45`).
  While `run=0` the sequencer is held cleared and the host SPI loader writes program
  memory (`src/pe_soc.v:30-42`).
- The time base is **primed**: `started` is 0 until the queue first presents a valid
  head, then latches and `tb` is (re)set to 0 that cycle; thereafter `tb` increments
  every cycle (`src/pe_soc.v:92-96`). So `tb==0` is aligned to the moment the first
  appointment is available, absorbing the sequencer's fetch/insert latency.
- **First permitted deadline = 0.** The first `SET/SHIFT` is inserted with
  `now==0` (reset value, `lib/seq/seq.ml:36`), so `head_key==0` and it fires at
  `tb==0` (`src/pe_soc.v:82`). Verified end-to-end by the UART `0x55` load→run test
  (`test/test.py`, `rtl/pe_soc_tb.v`).
- **Latent assumption (A2 runway):** priming aligns `tb=0` to the *first* head, but
  does not guarantee later appointments are enqueued before `tb` reaches their keys.
  This is exactly assumption A2 (`e[k] ≤ f[k]`) of the timely-delivery theorem
  (`formal/timely_z3.py`); it is proven at the model level, **not discharged on this
  RTL**. See §2/§4.

---

## 2. Late appointment — UNDECIDED (correctness gap), highest priority

**Current behavior:** firing is strict equality `fire = started & head_valid &
(tb == head_key)` (`src/pe_soc.v:82`), and `tb` increments unconditionally every
cycle (`src/pe_soc.v:96`). Therefore **if `tb` ever advances past an appointment's
key before that appointment is the head, the appointment never fires** — it is
silently stranded in the queue (its key stays `< tb` forever). This happens when:
(a) the sequencer inserts an appointment with `ins_key < tb` (insert arrived late —
A2 violated), or (b) two appointments share a key (see §5).

**RECOMMENDED:** fire on **due-or-overdue**, not equality:
`fire = started & head_valid & (tb >= head_key)` (unsigned, subject to the wrap rule
in §4). Because the head is always the minimum key (`rtl/pifo.ml:41-58`), `>=` drains
any overdue backlog in key order, one pop per cycle, so nothing is lost — overdue
events fire as soon as possible instead of never. Additionally raise a sticky
**`late` status flag** (`tb > head_key` at fire time) exported to the host, so lateness
is observable rather than silent (STANDARD.md §9 "a useful rejection beats an
unexplained malfunction"). Minimal change: one comparator in `src/pe_soc.v:82` plus a
status reg; mirror in the emulator's playback if/when the emulator models `tb`
(today the emulator only *emits* appointments, it does not simulate the time base —
`lib/emu/emu.ml:114`).

---

## 3. Queue full / backpressure — UNDECIDED (silent drop today)

**Current behavior:** insert only writes if a free slot exists:
`if_ (insert & free_found & (free_idx==i))` (`rtl/pifo.ml:84-88`). If the queue is
full, `free_found==0` and the insert is **silently dropped**; the PIFO exposes
`free_found` (`rtl/pifo.ml:99`) but `pe_soc` ties the sequencer's `q_ready` to
constant `1` (`src/pe_soc.v:56`) and ignores `free_found` (`src/pe_soc.v:105`,
`free_found` is dumped into `_unused`). So the sequencer believes every insert
succeeds. The sequencer *does* implement backpressure correctly **when told**: on
`~q_ready` it asserts `stalled` and does **not** advance `pc`, `now`, or the shifter
(`lib/seq/seq.ml:64-72,74-83`) — i.e. the pending instruction is preserved. The wiring
just never engages it.

**Also note (full + simultaneous pop):** `free_found` is computed from the *current*
valid bits (`rtl/pifo.ml:66-76`), so a pop and insert in the same cycle into a full
queue still sees `free_found==0` — the freed slot is not reused that cycle, and the
insert is dropped.

**RECOMMENDED:** wire `q_ready <= free_found` (or `free_found | pop`) from PIFO to
sequencer (`src/pe_soc.v:56`), making backpressure real; the existing `stalled` path
then preserves the instruction. Raise an **`overflow` status flag** if a drop ever
occurs (defensive, should be unreachable once `q_ready` is honored). This is a small,
high-value wiring fix and removes a silent-data-loss path.

---

## 4. Timestamp wrap — UNDECIDED (bounded horizon today)

**Current behavior:** `now`, keys and `tb` are 16-bit and compared as **unsigned
absolute** values (`ak <=: bk`, `rtl/pifo.ml:42`; `tb == head_key`,
`src/pe_soc.v:82`). `now` accumulates `delay` operands mod 2¹⁶ (`lib/seq/seq.ml:70`).
Once the cumulative schedule time exceeds 65 535 ticks, `now` wraps and absolute
comparison mis-orders a wrapped (small) key as "earliest", corrupting the schedule.

**Valid scheduling horizon (as built):** a single run's total scheduled time must be
**< 2¹⁶ = 65 536 time-base ticks**; at 50 MHz that is ~1.31 ms of wall time per
contiguous schedule. Long/continuous streams (STANDARD.md §3, §8) exceed this.

**RECOMMENDED:** adopt **relative (modular) comparison** against the time base:
compare `(key - tb)` as a signed 16-bit quantity (treat the half-range below `tb` as
"overdue", the half-range above as "future"). This extends usable schedule length to a
sliding 32 k-ahead window and composes with the §2 `>=` rule. Document the window
limit either way; publish it in the operating envelope (STANDARD.md §8).

---

## 5. Equal timestamps — UNDECIDED (events lost today)

**Current behavior:** the min-tree tie-breaks equal keys toward the operand on the
"a" side of each `combine` (`ak <=: bk` ⇒ `a_wins` on equality, `rtl/pifo.ml:42-43`),
which resolves to the **lower slot index** (slot index = free-slot fill order,
`rtl/pifo.ml:66-76`). But only **one appointment pops per cycle** (`rtl/pifo.ml:82`),
and `tb` advances every cycle (`src/pe_soc.v:96`). So two appointments sharing key `K`
behave as: the first fires at `tb==K`; next cycle `tb==K+1` while the second still has
`head_key==K`, and under the strict-equality rule (§2) it **never fires**. Equal
timestamps therefore currently **lose all but the first** appointment. There is no
atomic multi-pin update — appointments are inherently serialized one-per-cycle.

**RECOMMENDED:**
- Adopting the §2 `>=` fire rule already **fixes the loss**: both key-`K`
  appointments satisfy `tb >= K` on consecutive cycles, so the second fires at
  `tb==K+1` (one tick late, flagged). This is the minimal fix.
- Define the **semantics** explicitly: same-time appointments are applied in queue
  tie-break order (lowest slot index) on consecutive cycles — i.e. *near-atomic*, not
  truly simultaneous. For protocols needing genuinely simultaneous multi-pin edges
  (parallel bus, coordinated clock+data, STANDARD.md §4), either (a) accept 1-tick
  skew and document it, or (b) add a "fire all heads with `key==tb` this cycle" pop
  (a one-hot multi-pop), which is a larger datapath change and must earn its area.
- Define the **same-pin conflict** rule: two appointments on the same pin at the same
  tick resolve last-writer in tie-break order; recommend the assembler *reject* this
  statically (STANDARD.md §9) since it is almost always a program bug.

---

## 6. Synchronous read / sampling — IMPLEMENTED (narrow), with a model/RTL caveat

- There is **no `sample_pin` field** in the ISA. (The "(fire_time, pin, value,
  sample_pin)" 4-tuple described in some prose is aspirational; the appointment as
  built is the 3-tuple `(delta, pin, value)` — `lib/emu/emu.ml:79,85`,
  `rtl/pifo.ml` carries `key/pin/val` only.)
- Input is read **only** by `BRPIN`/`WAITPIN`, **point-in-time at the instruction's
  execution**, from `pin_in` (`lib/seq/seq.ml:51,92-101`; emulator
  `lib/emu/emu.ml:102-110` reads `input pin now`). There is **no capture buffer and no
  history** — one pin, one level, at execution time.
- **What a synchronous read synchronizes with:** `BRPIN`/`WAITPIN` are gated by
  `sync_ok = q_empty` (`lib/seq/seq.ml:52,93,99`): a reactive read does not proceed
  until the appointment **queue has fully drained**. So a read synchronizes with "all
  previously scheduled output has been emitted." This is the **full-drain
  synchronization rule** — it is the central constraint on the concurrency signature
  (STANDARD.md §5): independent streams cannot overlap a reactive read, because the
  read waits for the *entire* queue, not just its own stream.
- **Scheduled-sample offset** (`test/sampling`) is therefore a *program-level*
  construct: correct sampling of a slave's output is achieved by scheduling the
  `WAITPIN`/`BRPIN` at the right program point (after enough delay), not by a
  dedicated sample-time field.
- **Model/RTL caveat:** the emulator samples at `now` (schedule time,
  `lib/emu/emu.ml:103`), while the hardware samples at the execution cycle (`tb`
  domain). These coincide only under the drain rule; differential testing (STANDARD.md
  §6) must define the permitted timing relation here, not assume bit-identical timing.

**RECOMMENDED (decision, not yet code):** keep point-in-time sampling for v1 and state
its limits in the envelope (one input per reactive instruction, sampled at execution,
no min-pulse guarantee — see §10). A true scheduled-sample/capture queue is a
worthwhile but separate feature; do not advertise capture bandwidth until it exists.

---

## 7. Reactive rebase — UNDECIDED (model and RTL disagree)

**Current behavior:**
- Emulator: `WAITPIN` that is not yet satisfied does `s.now <- s.now + 1` and
  re-tests (`lib/emu/emu.ml:106-110`) — so the schedule clock **advances through the
  wait**, and the next appointment is scheduled relative to when the wait resolves.
- RTL: `WAITPIN`/`BRPIN` assert `stalled` and hold `pc`; they do **not** advance
  `now` (`lib/seq/seq.ml:92-101`). The free-running `tb` keeps counting
  (`src/pe_soc.v:96`). So after a long reactive wait, the next `SET` is enqueued with
  `ins_key = now` (unchanged across the wait) while `tb` has advanced far beyond it —
  i.e. `ins_key < tb` → a **late appointment** (§2), which under today's strict-
  equality rule is lost.

So the two implementations **disagree on which clock is rebased**: the emulator
rebases `now` to track real elapsed wait time; the RTL does not rebase at all.

**RECOMMENDED:** on a reactive resolution (WAITPIN satisfied / BRPIN taken-or-not),
**rebase the schedule clock to the time base**: `now <- tb` (reload the `now` register
from the live `tb`). Then post-wait appointments are scheduled relative to real time,
matching the emulator's intent and avoiding the late-drop. This is the single change
that makes clock-stretch / ACK-timed protocols correct at the chip level. Minimal
change: add a `now <-- tb` load in the WAITPIN/BRPIN resolution arms (needs `tb`
visible to the sequencer, or move the rebase into `pe_soc`). Must be reflected in the
emulator so the two stay in lockstep.

---

## 8. Reset / abort — IMPLEMENTED (defined) with two flagged gaps

- `seq_clear = reset | ~run` (`src/pe_soc.v:45`) clears, via `Reg_spec`'s synchronous
  clear (`lib/seq/seq.ml:20`): `pc, shifter, ctr_a, ctr_b, now, stalled, fetch_phase`
  all → 0 (`lib/seq/seq.ml:32-42`).
- PIFO: all `valid` bits clear (keys/pins/vals become don't-care) (`rtl/pifo.ml:28-33`
  with `~clear`).
- Integration: `started, tb, pins` → 0 (`src/pe_soc.v:93`). Host loader `cnt,
  load_addr, wr` → 0 (`src/pe_soc.v:31`).
- **Abort** = deassert `run` (`run=0`): asserts `seq_clear`, so a running transfer is
  cleanly torn down and the queue emptied; re-asserting `run` restarts from `pc=0`.
  Reload-another-protocol is: `run=0`, reload over SPI, `run=1` (STANDARD.md §1 item 6).

**GAP 1 — pins reset LOW, never released.** On reset `pins<=0` (`src/pe_soc.v:93`) and
`uio_oe` is hard-wired to `0xFF` (`src/pe_soc.v:104`), so every output is **driven
low** on reset and output-enable is always on. There is no bus-release (HiZ) on
reset/abort, even though the ISA has a `HiZ` value (`lib/isa/isa.ml:35`). For
open-drain protocols (I²C) and shared buses this is unsafe. **RECOMMENDED:** on
reset/abort drive `HiZ` (or make `uio_oe` track the `HiZ` appointments) so the chip
releases shared lines; decide per-pin reset level and document it.

**GAP 2 — program memory is not reset.** `prog_mem_flop` has no clear
(`src/prog_mem_flop.v`); flops power up X until loaded. Safe **only** because the host
loads before `run`, and the §MEM note pads all addresses. **RECOMMENDED:** keep "load
before run" as a documented precondition, and have the sequencer treat an unloaded
fetch as a defined NOP/`LOAD 0` or raise a status flag, rather than decoding X.

---

## 9. Config vs pending action — UNDECIDED (the decoupling-critical one)

**The question:** if a `SHIFT` (or `SET`) is enqueued, then `cfg_shiftdir` /
`cfg_shiftwidth` (or, hypothetically, pin mode) changes *before the appointment
fires*, does the queued action keep its original meaning?

**Actual answer (reassuring for the shifter, by construction):** configuration is
consumed at **enqueue time**, not at fire time, so a queued appointment already
carries its resolved payload:
- `SHIFT` reads `cfg_shiftdir`/`cfg_shiftwidth` and the shift register, computes the
  **bit value now**, and enqueues that concrete `value` (`lib/emu/emu.ml:82-90`;
  `lib/seq/seq.ml:74-83` enqueues `lsb shifter` as `q_value`). The appointment stored
  in the PIFO is `(key, pin, value)` with `value` already a literal 0/1/Z
  (`rtl/pifo.ml:86-87`). A later `SET cfg` changes `msb_first`/`width`
  (`lib/emu/emu.ml:73-76`) but **cannot retroactively alter an appointment already in
  the queue** — there is no late binding of config to queued entries.
- Likewise `SET` enqueues a literal `value` (`lib/seq/seq.ml:66-71`).

So the decoupling story holds for the config that exists today: **appointments are
snapshots, config binds at enqueue.** This should be stated as an explicit invariant
(and is a candidate for proof — STANDARD.md §7 "selection/execution correctness").

**Caveat / UNDECIDED edge:** `SET cfg` is itself a non-timed instruction that takes
effect immediately in program order (`lib/emu/emu.ml:73-76`), while the `SHIFT`s it
governs are those *fetched after it*. Because `SHIFT` resolves config at fetch/enqueue
and the sequencer fetches in program order, "config applies to subsequent shifts" is
well-defined **as long as fetch order is program order** — which holds (single
in-order PC). The only way to break it would be to make config bind at fire time or to
reorder fetch; neither exists. **RECOMMENDED:** freeze this as a documented invariant —
*"configuration binds at enqueue; queued appointments are immutable snapshots"* — and
add an assembler note that `SET cfg` affects only later-fetched `SHIFT`s. If any future
feature adds fire-time-resolved fields, it must snapshot them into the event instead.

---

## 10. External edge observation — UNDECIDED (no synchronizer / no guarantees)

**Current behavior:** the protocol inputs feed the sequencer **combinationally and
unsynchronized**: `pin_lvl = mux pin pin_in` (`lib/seq/seq.ml:51`) with `pin_in =
{uio_in, ui_in}` wired straight in (`src/pe_soc.v:56`). There is no 2-flop
synchronizer on these protocol inputs (contrast the SPI *loader*'s `host_sck`, which
*is* 2-flop synchronized — `src/pe_soc.v:24,33`). Sampling is point-in-time at the
`BRPIN`/`WAITPIN` execution cycle (§6).

Consequences, as built:
- **Synchronization latency:** 0 cycles modeled (direct combinational read) →
  metastability risk on asynchronous inputs; no defined setup/hold w.r.t. the sample.
- **Minimum pulse width:** an input level is only observed if it is present at the exact
  execution cycle of the reactive instruction; narrower pulses can be missed entirely.
  No guaranteed minimum detectable pulse.
- **Capture limits:** no capture buffer, no edge history; exactly one pin, one level
  per reactive instruction (§6). Input-event *rate* the chip can accept is therefore
  bounded by reactive-instruction throughput, not by any dedicated capture path.

**RECOMMENDED:** add a **2-flop synchronizer** on sampled protocol inputs
(`src/pe_soc.v`/`lib/seq/seq.ml` boundary) and publish: synchronizer latency (≈2
cycles), the resulting **minimum detectable pulse width** (≈2–3 `tb` ticks), and the
"one sample per reactive instruction, no capture queue" limit in the operating envelope
(STANDARD.md §8). Do not claim a capture bandwidth until a capture path exists.

---

## Open architectural decisions, ranked by impact on the concurrency signature (§5)

1. **Full-drain reactive-sync rule (`sync_ok = q_empty`, §6).** *Highest impact.* It
   forces a reactive read to wait for the **entire** queue to empty, so independent
   streams cannot overlap any reactive instruction — this directly blocks the
   "concurrent mixed protocols" signature. Deciding stream-local synchronization
   (per-stream drain / ownership / independent timing contexts) is the prerequisite to
   promising concurrency, and is the largest datapath change on this list.
2. **Reactive rebase `now <- tb` (§7).** Needed for *any* reactive protocol to be
   correct at chip level; today model and RTL disagree and post-wait appointments drop.
3. **Late/overdue fire rule `tb >= head_key` + `late` flag (§2).** Removes a silent
   event-loss path and is a 1-comparator change; also fixes equal-timestamp loss (§5).
4. **Queue-full backpressure wiring `q_ready <= free_found` (§3).** Removes silent
   drop; the stall machinery already exists.
5. **Equal-timestamp semantics (§5).** Decide near-atomic (1-tick skew, free) vs true
   multi-pop (area cost) for parallel/coordinated-edge protocols.
6. **Timestamp-wrap → relative comparison (§4).** Unlocks long/continuous streams
   beyond the ~1.31 ms horizon.
7. **Reset to HiZ / bus release (§8 GAP 1).** Needed for safe shared-bus (I²C) behavior.
8. **Input synchronizer + published pulse/capture limits (§10).** Metastability safety
   and honest envelope numbers.

**Summary of UNDECIDED items:** §2 late-event (silent loss — fix with `>=` + flag),
§3 queue-full (silent drop — wire `q_ready`), §4 wrap (bounded 16-bit horizon — go
relative), §5 equal-timestamps (lost today — fixed by §2, then pick atomicity model),
§7 reactive rebase (model/RTL disagree — load `now<-tb`), §8 GAP1 reset-to-low/never-
HiZ and GAP2 unreset memory, §10 unsynchronized point-in-time inputs. IMPLEMENTED and
documented: §1 start/priming, §6 sampling-by-reactive-read (narrow), §8 reset of
sequencer/queue/integration state, and the §9 **snapshot invariant** (config binds at
enqueue; queued appointments are immutable) — which is the clause that actually
preserves the decoupling story.
