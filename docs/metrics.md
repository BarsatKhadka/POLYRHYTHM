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
| Appointment issue rate | ~1 per 2 cycles → **~25 M appointments/s** @50 MHz | architectural | two-phase fetch = 2 clocks/instruction (`lib/seq`, `test/schedcert`) |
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
| Setup timing (SoC) | meets 50 MHz, WNS 0.00 (synth estimate; GDS STA clean) | measured | yosys+OpenSTA; LibreLane STA (3 corners) in the gds job |
| GDS sign-off | 0 routing violations, LVS clean, KLayout+Magic DRC clean | measured | LibreLane / IHP CMOS5L flow |

**Notes on honesty.** The architectural values (issue rate, timing resolution, reaction latency) follow
directly from the datapath but have not yet been back-annotated with routed timing; checklist **G5**
(reaction-latency benchmarks) and **G6** (edge-placement accuracy) will replace the estimates with
gate-level measurements, and **I1** will generate this whole table from CI commands so every number is
reproducible by one click. Pad/I-O timing is excluded throughout — CMOS5L pads are uncharacterized
(organizer constraint), handled by the pad-delay envelope (G22/B5).
