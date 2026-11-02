# PE-Chip — headline metrics (checklist G1)

One table of the numbers a user designs around. Each value names the command or artifact that
produced it. **Measured** = from a synthesis/STA/GDS run or a passing test; **architectural** = derived
from the datapath and pending a gate-level measurement (checklist G5/G6). This is the hand-maintained
seed for the eventual CI-generated version (checklist I1).

Toolchain: `export PATH=_opam/bin:$PATH` (OCaml) · `source local-flow/env.sh` (EDA).

| Metric | Value | Kind | Source / command |
|---|---|---|---|
| Clock frequency (submission) | 50 MHz (20 ns period) | measured | LibreLane STA on the SoC, `src/config_merged.json` (3 PVT corners) |
| Sequencer max frequency (standalone) | ~96 MHz | measured | `yosys` + `OpenSTA` on `lib/seq` (evidence.md) |
| Timing resolution | 1 tick = 1 cycle = **20 ns** @50 MHz | architectural | one appointment fire-time step = one time-base increment |
| Appointment queue depth | 16 entries | measured | `rtl/pifo.ml` (`depth = 16`), proven correct in z3 + differential |
| Appointment payload (A2) | 34 bits/entry: `mask[16] + values[16] + mode[2]` (atomic multi-pin) | measured | `rtl/pifo.ml`; `SETM` opcode 7, `formal/atomic_multipin_z3.py` + `rtl/pe_soc_setm_tb.v` |
| Dispatch capacity (fire, burst) | **1 appointment/cycle = 50 M dispatches/s** @50 MHz | architectural | the fire path pops + applies one queued appointment per clock; sustainable only while the 16-entry queue is pre-filled (a burst) |
| Sustained production (replenish) | **1 appointment per 2 cycles = 25 M/s** @50 MHz | architectural | two-phase fetch = 2 clocks/instruction; the sequencer cannot issue faster than this, so long runs are dispatch-limited by production, not by the fire path |
| Real-firmware throughput | **< 25 M/s** (LOAD/SETC/BRNZ/WAITPIN cost cycles but emit nothing) | architectural | measure per firmware via the certifier's cycle model (`test/certmodel`, `test/schedcert`) |
| Max single-pin edge rate | **25 MHz square wave** (1 edge/cycle = 50 M transitions/s), e.g. SPI SCK ≤ 25 MHz | architectural | one edge dispatched per cycle; a 25 MHz square needs an edge every 20 ns = every clock → within dispatch capacity, at the burst limit |
| Scheduling horizon | **32-bit time base → 2^31 ticks (~43 s @50 MHz)**, wrap-safe serial-number compare (A1) | measured | `src/pe_soc.v`; `formal/wrap_safe_time_z3.py` + `rtl/pe_soc_wrap_tb.v` |
| Reaction latency (input edge → dependent output) | **2 cyc / 40 ns** produce; 4 cyc / 80 ns end-to-end | measured | `dune exec ./test/latency/latency_test.exe` (real sequencer in Cyclesim) |
| Hardware threads | 1 (v1); N planned (A8) | measured | single program context today |
| Protocols demonstrated | **~41** across 6+ families | measured | core (8) + `test/breadth` (16) + `test/breadth2` (9) + `test/breadth3` (5 hostile) + `test/breadth4` (3 hostile) |
| Area — sequencer | ~13,500 µm² (grew with MSB-first shift + 32-bit `now` + SETM side-band) | measured | `yosys` synth on `src/sequencer.v` |
| Area — PIFO (16 entries) | 106,397 µm² (A2: payload widened 6→34 bits for atomic multi-pin) | measured | `yosys` synth on `src/pifo.v` |
| Area — submission SoC (flop memory) | **306,601 µm²** (**4×4 tiles, ~50% density**) after A2 (wide queue) + A3 (RX FIFO, edge-capture, input synchronizers); GDS-confirmed | measured | `yosys` synth on `src/pe_soc.v` + the GDS run |
| Input synchronization (A6) | two-flop, **2-cycle** documented latency on all 16 input pins | measured | `src/pe_soc.v` `pin_s1`/`pin_s2`; `docs/input_appointments.md` |
| Receive path (A3/A4) | 16-entry × 18-bit RX FIFO `(tag, data)` + overflow flag + parallel read-back | measured | `src/pe_soc.v`; `rtl/pe_soc_a3_tb.v` |
| Hardware threads (A8, concurrency variant) | **N=4** contexts, shared PIFO, round-robin token, disjoint ownership; **440,531 µm²** (~73% at 4×4 → hardens at 6×4/8×4 or N=3) | measured | `src/pe_soc_mt.v`; `rtl/pe_soc_mt_tb.v` (C9 + spatial B4); yosys synth |
| Area — program SRAM (512×32, Track 2) | 79,720 µm² (~14.5% of 6×4) | measured | prior IHP SRAM harden (`docs/sram-solution.md`) |
| **Post-PnR routed STA (authoritative, CORRECTED)** | **typ: setup WNS 0.00 ns (MET). fast: setup WNS −0.73 ns (VIOLATED). slow: setup WNS −20.2 ns (VIOLATED), setup TNS −20,795 ns.** Hold: typ/slow 0, fast −0.068 ns. The design meets 50 MHz **only at the typ corner**; fast and slow do NOT close. | measured | LibreLane/OpenROAD `55-openroad-stapostpnr` metrics from the gds artifact (`timing__setup__wns__corner:*`) — downloaded + read, not inferred from the job completing |
| ⚠️ Prior claim retracted | "meets 50 MHz, WNS 0.00, 3 corners clean" was WRONG — a *synth estimate*, not the routed STA; the GDS job completing does not imply positive slack. The routed numbers above supersede it. The chip is a **typ-corner 50 MHz** part; across PVT it needs timing-closure work (pipeline the PIFO min-select / fire path — the slow-corner worst path is a long flop→flop combinational path) or a lower documented clock. | note | — |
| Timing-closure step 1 (DONE): pipeline the PIFO head | The PIFO `head_*` outputs are now **registered** (`rtl/pifo.ml`, `head_*_r`): the min-select tree + payload mux terminate at a flop, so the SoC's `tb-head_key`/fire/masked-write fabric no longer sits combinationally in series with the tree. Cell-delay worst reg→reg path (typ, 20 ns): **SoC 13.42→11.96 ns**, PIFO 11.32→10.18 ns. Popped slot masked same cycle (`eff_valid`) → no stale-head double-fire. | measured | `yosys`+`OpenSTA` on `src/pifo.v`/`src/pe_soc.v`; verified by `formal/pifo_diff_tb.v` (20k-op, pipelined independent ref), `formal/pifo_mutation.sh` (5/5 incl. pipeline mutant), all whole-chip tbs, `dune runtest` |
| ⏳ Routed STA re-measure pending | The post-PnR numbers in the row above are for the PRE-pipeline netlist. A fresh gds run on the pipelined design is required before the routed fast/slow slacks can be restated; cell-delay shows a ~1.5 ns improvement but that does not by itself close the 20 ns routed slow gap. Until the new routed STA lands, the typ-corner-50 MHz / PVT-safe-lower-clock position stands. | note | next `tt-gds-action` run |
| GDS sign-off | 0 routing violations, LVS clean, KLayout+Magic DRC clean | measured | LibreLane / IHP CMOS5L flow |

**Notes on honesty.** The architectural values (issue rate, timing resolution, reaction latency) follow
directly from the datapath but have not yet been back-annotated with routed timing; checklist **G5**
(reaction-latency benchmarks) and **G6** (edge-placement accuracy) will replace the estimates with
gate-level measurements, and **I1** will generate this whole table from CI commands so every number is
reproducible by one click. Pad/I-O timing is excluded throughout — CMOS5L pads are uncharacterized
(organizer constraint), handled by the pad-delay envelope (G22/B5).
