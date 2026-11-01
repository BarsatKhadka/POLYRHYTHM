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
| Appointment issue rate | ~1 per 2 cycles → **~25 M appointments/s** @50 MHz | architectural | two-phase fetch = 2 clocks/instruction (`lib/seq`, `test/schedcert`) |
| Scheduling horizon (current) | 16-bit time base → 65,536 ticks (~1.31 ms) | measured | `src/pe_soc.v` time base width; wrap-safe 32-bit path proven (`formal/wrap_safe_time_z3.py`) |
| Reaction latency (input edge → dependent output) | **2 cyc / 40 ns** produce; 4 cyc / 80 ns end-to-end | measured | `dune exec ./test/latency/latency_test.exe` (real sequencer in Cyclesim) |
| Hardware threads | 1 (v1); N planned (A8) | measured | single program context today |
| Protocols demonstrated | **~33** across 6+ families | measured | `test/breadth` (16) + `test/breadth2` (9) + core (UART/SPI/I2C/JTAG/PS2/WS2812/1-Wire/Manchester) |
| Area — sequencer | 6,392 µm² | measured | `yosys` synth (evidence.md) |
| Area — PIFO (16 entries) | 40,448 µm² | measured | `yosys` + `OpenSTA` on `rtl/pifo.ml` |
| Area — submission SoC (flop memory) | ~186,000 µm² (3×4 tiles, ~41% density) | measured | `yosys` synth on `src/pe_soc.v` + the GDS run |
| Area — program SRAM (512×32, Track 2) | 79,720 µm² (~14.5% of 6×4) | measured | prior IHP SRAM harden (`docs/sram-solution.md`) |
| Worst setup / hold slack (SoC) | +11.6 ns / +0.1 ns of 20 ns | measured | LibreLane STA, 3 corners (`runs/.../final`) |
| GDS sign-off | 0 routing violations, LVS clean, KLayout+Magic DRC clean | measured | LibreLane / IHP CMOS5L flow |

**Notes on honesty.** The architectural values (issue rate, timing resolution, reaction latency) follow
directly from the datapath but have not yet been back-annotated with routed timing; checklist **G5**
(reaction-latency benchmarks) and **G6** (edge-placement accuracy) will replace the estimates with
gate-level measurements, and **I1** will generate this whole table from CI commands so every number is
reproducible by one click. Pad/I-O timing is excluded throughout — CMOS5L pads are uncharacterized
(organizer constraint), handled by the pad-delay envelope (G22/B5).
