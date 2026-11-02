# PE-Chip — public bug log (checklist E20)

Every bug found **and fixed** over this project, in the open. The project rule is
*"every bug found gets a regression test before the fix merges"* (ROADMAP Rules),
so each entry below names four things:

1. **Symptom** — what was observed to be wrong.
2. **Root-cause class** — the *category* of mistake (not just the line), so the
   pattern is visible across bugs.
3. **Check that should have caught it** — the kind of gate that, had it existed
   earlier, would have caught it at the source.
4. **Regression test now guarding it** — the concrete command that fails today if
   the bug is reintroduced.

Mined from the git history, `docs/ablations.md` (G9), `docs/iteration-5.md` (the
queue red-team) and `docs/outside_review.md` (self-red-team R1–R5). Evidence
discipline per `docs/STANDARD.md`: no claim stronger than the command behind it.

## Root-cause class taxonomy

| Class | Meaning | Bugs |
|---|---|---|
| **CLK** — synchronous-memory / clocking interface | registered-read latency, phase, CDC not modelled | #1, #9 |
| **TIME** — two-clock / schedule-time model | schedule clock vs free-running time base disagree | #2, #5 |
| **SCHED** — scheduler firing policy | equal/overdue timestamps, ordering | #3, #4 |
| **FEAT** — model↔RTL feature gap | a config/feature in the model not propagated to RTL | #6 |
| **LOSS** — silent data loss | a full queue/FIFO drops instead of stalling/flagging | #7, #8 |
| **STA** — timing closure | microarchitecture that does not meet the clock | #10 |
| **PIN** — resource/pin allocation | two functions contend for one pin | #11 |
| **PHYS** — physical / PDN / netlist flow | PDN hookup, gate-level primitive ordering, CI gate | #12, #13, #14, #16 |
| **FALSE** — false alarm | reported bug that was the test's own misconfig | #15 |

## The bugs

### #16 — GDS success did not require routed timing closure — class PHYS

- **Symptom:** a GDS could be generated while routed PVT corners had negative
  setup/hold slack. The metrics generator also kept emitting an older passing
  setup/hold claim, so regeneration could restore the misleading status.
- **Root cause:** GDS generation and timing closure were treated as one result;
  no required CI check inspected each routed corner's metrics. The headline
  generator carried unqualified timing constants from an earlier harden.
- **Should have caught it:** a required gate on extracted post-route STA from the
  same CI run, with explicit corner coverage, clock-period agreement and evidence
  publication on failure.
- **Fix / guard:** `gds / timing_signoff` runs
  `tools/ci/check_routed_timing.py`; it rejects negative setup/hold slack, nonzero
  timing/slew/capacitance violations, incomplete annotation and missing evidence.
  `python3 -m unittest discover -s tools/ci/tests -v` supplies the passing control
  and deliberate failure controls. The generators now label closure pending.
  A downloaded historical routed artifact was correctly rejected locally
  (slow setup slack −5.458 ns, 313 setup violations); this is not a measurement
  of the current RTL. The new CI gate itself awaits its first branch run.

### #1 — Two-phase fetch: dead silicon (`0x00`) — class CLK
- **Symptom:** whole-chip sim loaded a UART program over the host port, ran it,
  and pin0 emitted `0x00` — no correct instruction ever executed, no appointment
  emitted (`docs/ablations.md §2`, `docs/evidence.md` "COMPLETE CHIP").
- **Root cause:** a *combinational* fetch of the **registered** program memory
  (flop array / IHP 512×32 SRAM, 1-cycle registered read). The sequencer decoded
  the memory's previous/unclocked output.
- **Should have caught it:** a whole-chip RTL sim against a *registered* memory
  behavioural model (not a zero-latency array), or chip-level cosim vs the emulator.
- **Fix / guard:** `fetch_phase` two-phase fetch (`lib/seq/seq.ml`). Regression:
  `iverilog … src/pe_soc.v rtl/sram_behav_sim.v rtl/pe_soc_tb.v; vvp` emits `0x55`;
  `dune exec ./test/execsim/execsim.exe` confirms the appointment stream is
  unchanged (fix is timing-neutral).

### #2 — Reactive-rebase: post-`WAITPIN` appointment stranded — class TIME
- **Symptom:** after a reactive stall (I²C clock-stretch, ACK-branch, SPI-slave
  recognizer), the next edge never fired in the chip; emulator and RTL disagreed
  on **absolute** fire-time across the wait (`docs/ablations.md §4`).
- **Root cause:** `now` (schedule clock) was **frozen** during an unsatisfied
  `WAITPIN` while the free-running time base `tb` kept counting → the post-wait
  `SET` was enqueued with `ins_key = now` already in the past (`ins_key < tb`), so
  under due-or-overdue firing it was never reached / stranded.
- **Should have caught it:** an execution-spec lockstep that compares **absolute**
  (not delta) fire-times across a `WAITPIN`.
- **Fix / guard:** `now <- now + 1` on an unsatisfied `WAITPIN` (`lib/seq/seq.ml`),
  gated by `sync_ok = q_empty`. Regression: the reactive lockstep case in
  `dune exec ./test/execsim/execsim.exe`.

### #3 — Equal-timestamp / overdue appointment loss (strict `==`) — class SCHED
- **Symptom:** two appointments sharing a fire-time, or any appointment the time
  base had already passed, were silently stranded — breaks coincident multi-pin
  edges (SPI clk+data, parallel buses) (`docs/ablations.md §1`, `docs/iteration-5.md §1`).
- **Root cause:** a strict `tb == head_key` fire condition. One pop/cycle + `tb++`
  each cycle means the second of two equal-key entries has `head_key < tb` forever.
- **Should have caught it:** a differential/execsim case scheduling two edges at the
  same tick, comparing absolute fire-times.
- **Fix / guard:** due-or-overdue firing `fire = started & head_valid & (tb >=
  head_key)` + a sticky host-visible `late` flag (`src/pe_soc.v`). Regression:
  multi-pin / coincident-edge cases in `dune exec ./test/execsim/execsim.exe`;
  firing-rule property in `python3 formal/timely_z3.py`.

### #4 — Δt reference ambiguity (determinism hole) — class SCHED
- **Symptom (design-time red-team):** "after 434 cycles" — after *what*? If Δt were
  measured from when the instruction executed, two programs with identical
  instructions could produce different waveforms depending on how far the sequencer
  ran ahead (`docs/iteration-5.md §2`). This would void the determinism claim.
- **Root cause:** no defined origin for a delay operand.
- **Should have caught it:** a model/RTL agreement that fixes Δt to the previous
  *edge*, provable independent of issue timing.
- **Fix / guard:** explicit `now` register — Δt is always relative to the previous
  appointment's fire-time, never to instruction execution. Regression: the
  instruction-count-independence is exactly what `dune exec ./test/fuzz/fuzz_test.exe`
  (RTL == emulator on random programs) exercises; `docs/execution_spec.md §0`.

### #5 — Simultaneous edges on a differential pair — class TIME
- **Symptom (red-team):** a one-cycle skew between two same-timestamp appointments
  is harmless for I²C but **fatal** for Ethernet (50% of a symbol) and wrong for a
  differential pair / USB SE0 where skew is exactly what must not happen
  (`docs/iteration-5.md §1`).
- **Root cause:** one pop per cycle cannot apply two coincident edges on the same
  clock edge.
- **Should have caught it:** an atomic multi-pin write primitive + its algebra proof.
- **Fix / guard:** the `SETM` atomic masked multi-pin write (ISA-v2, A2) applies a
  whole masked bundle on one edge. Regression: `python3 formal/atomic_multipin_z3.py`
  (order-independent compose, later-wins, oe/HiZ) + `test/execsim` multi-pin case.

### #6 — MSB-first `SHIFT` ignored `SET_CFG` (fuzzer-found) — class FEAT
- **Symptom:** differential fuzzing diverged on **306 / 3000** programs — the RTL
  `SHIFT` always emitted LSB-first / width-8, ignoring `SET_CFG`
  (`docs/ablations.md §3`, commit `f5cc993`).
- **Root cause:** an ISA-v2 feature (shift direction/width config) present in the
  emulator but not wired into the generated RTL — a model↔RTL feature gap.
- **Should have caught it:** differential fuzzing that drives `SET_CFG` and compares
  RTL vs emulator across random programs (which is what found it).
- **Fix / guard:** shift config applied in the RTL. Regression:
  `dune exec ./test/fuzz/fuzz_test.exe` (0 mismatches) + the named SPI MSB-first
  cosim in `dune exec ./test/execsim/execsim.exe` (commit `4649fc2`).

### #7 — Queue backpressure: silent drop on full — class LOSS
- **Symptom (red-team / proof):** with `q_ready` tied high, a full PIFO drops an
  insert silently; a dense multi-pin burst loses edges with no signal
  (`docs/ablations.md §5`).
- **Root cause:** the sequencer believed every insert succeeded; the PIFO writes
  only `if free_found`, so overflow is silent.
- **Should have caught it:** an unbounded no-loss/stall-not-drop property on the RTL.
- **Fix / guard:** `q_ready <- free_found` backpressure (`src/pe_soc.v`); on
  `~q_ready` the sequencer stalls and preserves the pending instruction. Regression:
  `python3 formal/backpressure_z3.py` (no loss/dup/reorder, occ ∈ [0,N], refusal
  exactly at full, + non-vacuity control).

### #8 — RX FIFO: double-pop / silent overflow on host read-back — class LOSS
- **Symptom:** host read-back of the A3/A4 RX FIFO could advance the read pointer
  more than once per host read (async read-enable), and a push to a full FIFO must
  not silently overwrite (`src/pe_soc.v` RX FIFO, `docs/input_appointments.md`).
- **Root cause:** an asynchronous host read-enable crossing into the chip clock
  domain without edge-detection, plus the input-side dual of the backpressure loss.
- **Should have caught it:** a host-driven scenario that reads several FIFO words
  back in sequence and checks every value, and a sticky overflow flag.
- **Fix / guard:** double-flop + edge-detect on the read-advance (`rdadv_sync`) so
  one host read pops exactly one entry, and a sticky `rx_overflow` on full.
  Regression: `bash host/run_host.sh` asserts the read-back sequence
  `['0xa500','0x500','0xa000']`; `rtl/pe_soc_a13_tb.v` reads `rx_overflow` back.

### #9 — (see #1) registered-SRAM read latency — class CLK
Covered by #1; kept in the taxonomy because the same registered-read latency class
also governs the Track-2 IHP 512×32 SRAM macro hookup (`docs/sram-solution.md`).

### #10 — Linear min-select ripple misses 50 MHz — class STA
- **Symptom:** OpenSTA reported the PIFO head-key path at **−4.9 ns** setup slack —
  the design did not close 20 ns timing, so there was no valid GDS
  (`docs/ablations.md §6`, `docs/evidence.md` TT section).
- **Root cause:** the min-select was a linear fold of comparators → a ~23 ns ripple
  chain.
- **Should have caught it:** STA on the synthesized PIFO/core (zero-delay functional
  sim cannot see it).
- **Fix / guard:** balanced-tree min-select (depth log₂16 = 4), `rtl/pifo.ml` →
  **+10.6 ns** slack. Regression: `yosys` synth + `OpenSTA` on `src/pifo.v`
  (`docs/metrics.md`, `eval`/`local-flow`); `python3 formal/minsel_z3.py` proves the
  tree still returns the min valid key.

### #11 — A13 telemetry read-back collided with the A3 RX input pin — class PIN
- **Symptom:** the A13 status read-back needed spare input bits, but a naive
  assignment put the status-select on `ui_in[6]`, which the A3 RX testbench already
  uses as a protocol **input** pin (UART RX) — a pin-usage collision.
- **Root cause:** two features allocated to the same spare `ui_in` bit; `info.yaml`
  defines `ui[0..3]` fixed (host port + run) and leaves `ui[4..7]` as spares, which
  were over-subscribed.
- **Should have caught it:** a pin-allocation audit of the spare `ui_in` bits across
  all features (A3 RX, A4 read-back, A13 telemetry).
- **Fix / guard:** read-enable → `ui_in[4]`, pop/advance → `ui_in[5]`, status-select
  → `ui_in[7]`, and **`ui_in[6]` left free for a protocol input pin** (`src/pe_soc.v`
  comment at line ~260). Regression: `rtl/pe_soc_a13_tb.v` (reads status back,
  `q_hiwater=5`) + the A3 RX TB still passing; `bash host/run_host.sh`.

### #12 — SRAM PDN stripe-extension catch-22 — class PHYS
- **Symptom (Phase 2):** the in-chip SRAM macro would not integrate — a power-delivery
  hookup catch-22 (`641326c`, `docs/sram-solution.md`).
- **Root cause:** the macro's power stripes needed a **post-`pdngen` stripe-extension**
  step the default flow did not perform; it was a placement/PDN integration problem,
  not a macro problem (`f1bf23a`).
- **Should have caught it:** LVS + PDN-connectivity check on the macro power nets.
- **Fix / guard:** the ODB stripe-extension step (`odb_stripes.py`,
  `librelane_plugin_prism_pdn.py`); result: LVS and DRC clean at the SRAM tile
  (`1cf0a10`). Guard: LibreLane LVS/DRC in the GDS flow.

### #13 — `gl_test` IHP UDP primitive forward-reference — class PHYS
- **Symptom:** gate-level sim failed on `ihp_dff_r` — a UDP primitive referenced
  before it was defined (`76ec0f5`, `d0afd83`).
- **Root cause:** gate-level netlist read order — the IHP UDP primitive definitions
  must be read **first**.
- **Should have caught it:** the `gl_test` CI job itself (which did, once wired).
- **Fix / guard:** read the IHP UDP primitives first (robust fix). Guard: the TT
  `gl_test` CI job now SUCCESS (`ROADMAP` F1; `docs/verification_dashboard.md`).

### #14 — GDS CI missing the sign-off DRC gate — class PHYS
- **Symptom:** the GDS CI passed without a real sign-off DRC count (`b783bbe`).
- **Root cause:** KLayout DRC was not enabled as a CI gate; the Magic-DRC count is
  known IHP false-positive noise.
- **Should have caught it:** a CI gate asserting KLayout DRC = 0.
- **Fix / guard:** enable KLayout DRC in the GDS CI (`f1f3474`); sign-off is KLayout
  DRC 0 / LVS 0 / antenna 0 (`docs/area_by_block.md`, `docs/metrics.md`).

### #15 — cocotbext-uart "per-byte mangling" — class FALSE (false alarm)
- **Symptom:** a third-party cocotb UART sink reported per-byte mangling, suggesting
  the chip only ever worked for `0x55` (`docs/outside_review.md` R1).
- **Root cause:** the sink's own **baud configuration**, not the DUT.
- **Should have caught it:** sweeping the DUT over all 256 bytes with a correct
  LSB-first receiver (which cleared it).
- **Fix / guard:** `test/uartgen` runs `uart_prog` over **all 256 bytes** through the
  golden model + a correct receiver: 0 mangled — now a standing regression.

## Status

All 15 are **found + fixed + regression-guarded** (or, for #4/#5/#7, closed by a
design primitive with a proof/differential guard). The three that were *runtime*
bugs on real artifacts — two-phase fetch (#1), reactive-rebase (#2), the min-select
ripple (#10) — are the three `docs/ablations.md` cites as "not thought experiments."
The remaining outside-review questions (R2–R5 in `docs/outside_review.md`) are open
for an external reviewer, not logged here as fixed bugs.
