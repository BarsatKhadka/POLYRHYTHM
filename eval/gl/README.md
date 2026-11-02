# eval/gl — SDF-annotated gate-level simulation flow

One cell-delay back-annotation flow that advances four checklist items:

| item | what | headline |
|------|------|----------|
| **E21** | whole-chip GL sim with back-annotated **gate delays**, typ + fast + slow | 3 protocols × 3 corners **PASS**, 0 SDF errors |
| **G6**  | output **edge-placement accuracy** (SDF gate vs zero-delay functional) | max **240 ps** (typ) → **3333× margin** on an 800 ns bit |
| **E22** | **pad-delay envelope** (uncharacterised CMOS5L pads, injected 0..800 ns) | decode window ≈ **one bit (~760 ns)** wide; 0..20 ns budget passes with >300 ns margin |
| **F7**  | **dynamic power** per protocol (OpenSTA activity, from a GL VCD) | **4.38 mW** typ (UART edge-train activity) |

Reproduce:

```bash
cd /Users/barsat/PE-Chip && bash eval/gl/run_gl.sh
# results -> eval/gl/logs/results.txt ; per-step logs -> eval/gl/logs/
```

The script is best-effort per step (one failing step is logged and the run
continues). Nothing under `src/` or `rtl/` is modified; all build artefacts land
in `eval/gl/build/`, all logs in `eval/gl/logs/`.

---

## 1. Netlist + SDF — method and HONEST SCOPE

```
yosys:   read_verilog src/{pe_soc,sequencer,pifo,prog_mem_flop}.v
         blackbox prog_mem            # keep the program store as a MACRO (see below)
         flatten; synth -flatten; dfflibmap -liberty <lib>; abc -liberty <lib>
         write_verilog /tmp/pe_gate.v          # 1617 std-cell flops (sg13g2_dfrbpq_1)
OpenSTA: read_liberty <corner.lib>; read_verilog /tmp/pe_gate.v
         link_design tt_um_barsat_pe_chip; create_clock -period 20 clk
         write_sdf  build/pe_<corner>.raw.sdf
post:    collapse min::max triples to the LATE value, drop zero INTERCONNECT lines
         -> build/pe_<corner>.cells.sdf (≈ 39 894 IOPATHs)
```

**This is a CELL / gate-delay SDF from the sg13g2 timing library.** Every
`INTERCONNECT` (routed RC) delay in the OpenSTA output is **0.0** — there is no
placement or routing in scope. **It is NOT a post-route interconnect SDF.** A
routed SDF with real net RC needs a full LibreLane place-and-route run
(`write_sdf` after `grt`/`drt` + parasitic extraction); that is out of scope
here. So every edge-placement / power number below reflects **gate propagation +
flop clk→Q delays only**; routed nets would add (modestly, for a tile this size)
on top.

**Program memory kept as a macro.** `prog_mem` is blackboxed in synthesis and
linked behaviourally (`src/prog_mem_flop.v`, which has an `` `ifdef SIM `` zero-init)
into the GL sim. This is both realistic — the program store is a flop-array /
SRAM *macro* (Track-2 uses the IHP 512×32 hard macro), not random logic — and
necessary: a synthesised flop array powers up to X, and a sequencer `pc` overrun
into unwritten words then propagates X under gate-level X-pessimism (RTL is
X-optimistic and hides it). Keeping the macro behavioural makes the overrun read
NOP (`0`) exactly as RTL does, so the comparison is apples-to-apples. All
control + datapath logic (sequencer, PIFO, time base, pin driver, SPI loader) is
**real gates**.

**Icarus plumbing** (auto-handled by the script):
* the sg13g2 cell models use `ifnone` edge-sensitive specify paths Icarus rejects
  — `lib/sanitize_models.py` drops the state-dependent paths and demotes `ifnone`
  to unconditional (delays are `(0,0)` placeholders anyway; SDF supplies the real
  numbers, and OpenSTA emits unconditional IOPATHs, so this is exactly consistent);
* the UDP primitives (`ihp_dff_r`, …) are read first from `test/ihp_udp_prims.v`;
* `$sdf_annotate` ignores its min/typ/max selector in this Icarus, and OpenSTA
  writes `min::max` with an empty typ, so `lib/postprocess_sdf.py` collapses each
  triple to the **late/max** value (worst-case late paths).

### Static timing (max path, 20 ns / 50 MHz target)

| corner | lib | slack | critical path | implied fmax |
|--------|-----|------:|--------------:|-------------:|
| typ  | 1.20 V 25 °C  | **+6.334 ns MET**   | 13.54 ns | ~73.8 MHz |
| fast | 1.32 V −40 °C | **+10.828 ns MET**  |  9.17 ns | ~109 MHz |
| slow | 1.08 V 125 °C | **−1.197 ns VIOLATED** | 21.20 ns | ~47.2 MHz |

Honest note: the chip **meets 50 MHz at typ and fast**; the **slow** corner
(1.08 V, 125 °C) misses the 20 ns setup by **1.2 ns** on one register-to-register
path (~47 MHz). Running the slow corner at the 1.35 V slow lib, or derating the
clock to ~21 ns, closes it. The GL *functional* sims still PASS at slow (below)
because the exercised stimuli do not sensitise that single critical path to a
capture failure — STA is the worst-case bound, the sim is the exercised case.

---

## 2. E21 — whole-chip GL sim with back-annotated gate delays

The committed whole-chip TBs are run against the **gate netlist** with the
corner SDF `$sdf_annotate`d onto the DUT (`+sdf=<file>` plusarg), the sanitized
sg13g2 cell models, the UDP primitives and the behavioural program-memory macro.
`rtl/pe_soc_setm_tb.v` and `rtl/pe_soc_wrap_tb.v` are used unmodified (an
`$sdf_annotate` line is injected into a build copy by `sed`; the repo files are
untouched). The A3 UART-RX TB (`rtl/pe_soc_a3_tb.v`) probes the capture FIFO
array `dut.rx_mem[i]`, which does **not** survive synthesis as an indexable
memory, so `tb/pe_uart_gl_tb.v` runs the identical A3 program + UART frame and
recovers the byte through the **A4 parallel pin read-back port** instead (no
internal probe) — a strictly pin-level check, closer to a real bring-up test.

| protocol (checklist) | typ | fast | slow | SDF errors |
|----------------------|-----|------|------|-----------:|
| SETM atomic / HIZ / later-wins (A2) | PASS | PASS | PASS | 0 |
| wrap-safe appointment > 2¹⁶ (A1)    | PASS | PASS | PASS | 0 |
| UART-RX recognise 0x53, pin read-back (A3) | PASS | PASS | PASS | 0 |

All nine runs pass with back-annotated gate delays and zero SDF-annotation
errors. (`TIMINGCHECK`/setup-hold entries are not modelled by Icarus — path
delays are what we annotate; see logs.)

---

## 3. G6 — output (register-boundary, pads excluded) edge-placement accuracy

Stimulus `tb/pe_g6_tb.v`: an OUTPUT protocol — 16 scheduled `SET` edges drive
`uo_out[0]` as a square wave, half-period 40 ticks = 800 ns (one "bit"), looping
over the 64-word program store. The pin transition time is captured from the VCD
(not clk-sampled) in both the zero-delay **functional** run and the SDF
**gate** run; `lib/edge_error.py` pairs edges and reports
`error = t_gate − t_functional`.

| corner | paired edges | min | mean | **max** | margin vs 800 ns bit |
|--------|-------------:|----:|-----:|--------:|--------------------:|
| typ  | 22 | 230 | 235.0 | **240 ps** | 3333× (0.030 %) |
| fast | 22 | 160 | 160.0 | **160 ps** | 5000× (0.020 %) |
| slow | 22 | 370 | 380.0 | **390 ps** | 2051× (0.049 %) |

Histogram (typ) is bimodal at 230 ps (falling) / 240 ps (rising) — i.e. the error
is just the **constant clk→pad propagation delay** of the registered output, not
jitter. For a real 115 200-baud UART (8.68 µs bit) the margin is ~36 000×; for a
1 Mbps SPI-class edge (1 µs) still ~4000×. **The appointment engine places output
edges to within ~0.4 ns of the ideal across all corners — far inside any
protocol's bit tolerance.** (Routed interconnect would add a small further fixed
offset; same conclusion.)

---

## 4. E22 — pad-delay envelope (uncharacterised CMOS5L pads)

The CMOS5L I/O pads have no timing characterisation, so `tb/pe_e22_tb.v` injects
a lumped input+output pad delay `PAD_NS` (transport delay on the UART input line
and the read-back bus) and asks whether the UART-RX decode still recovers 0x53.
`CAL_NS` models a nominal sampler calibration pre-offset; the effective timing
error is ≈ `(PAD − CAL)`. Run functional (the decode check reads the capture FIFO,
probeable on RTL; pad delay dominates the sub-ns cell delay regardless).

| calibration CAL | decode PASS range | first FAIL | window width |
|-----------------|-------------------|-----------:|-------------:|
| 0 ns    | 0 … 350 ns  | 380 ns | ~380 ns |
| 400 ns  | 0 … 700 ns  | 780 ns | ~760 ns |

The tolerated pad-delay window is ≈ **one UART bit wide (~760 ns)** and simply
**shifts with the calibration offset** (centre ≈ CAL): decode holds while the
accumulated pad delay keeps the sampler within ±½ bit of the bit centre, then the
sampler steps into the adjacent bit (byte reads 0xA6 = 0x53 shifted). **The
requested 0..20 ns pad budget decodes correctly with >300 ns of margin on either
side** — i.e. plausible CMOS5L pad delays (order ns) are negligible for
tick-cadenced protocols at 50 MHz. The actionable number for bring-up: calibrate
the sampler to the measured round-trip pad delay and you keep ~±380 ns (±½ bit)
of tolerance around it.

---

## 5. F7 — dynamic power per protocol

VCD from the GL run (UART edge-train activity) → OpenSTA `read_power_activities
-vcd` + `report_power` (≈ 38 000 pin activities annotated; clock defined at 20 ns
via SDC). Activity-based **estimate** — cell-delay / no-routing model, one
representative workload.

| corner | internal | switching | leakage | **total dynamic** |
|--------|---------:|----------:|--------:|------------------:|
| typ  | 4.37 mW | 10.2 µW | 1.69 µW | **4.38 mW** |
| fast | 5.25 mW | 13.5 µW | 3.98 µW | **5.26 mW** |
| slow | 3.52 mW |  7.65 µW | 6.90 µW | **3.53 mW** |

Power is dominated (~99 %) by sequential **internal (clock-pin) power** of the
1617 flops clocking at 50 MHz; switching and leakage are <0.5 %. (OpenSTA warns
the VCD's measured clock period differs from the SDC 20 ns — the clock-dominated
internal term is computed from the SDC clock, so the estimate stands; logged.)

### Per-thread estimate (from the eval/scaling sweep)

`eval/scaling` gives `area_mt(N) ≈ 93k + 86.8k·N µm²` — a fixed shared cost (PIFO
+ time base + loader) plus a per-thread cost (sequencer + program store). Taking
dynamic power as first-order proportional to switched/clocked cell count (≈ area)
at the **same activity and 50 MHz**, split the measured typ 4.38 mW (N=1,
area ~180 k µm²) into fixed ≈ 52 % and per-thread ≈ 48 %:

| threads N | area (µm²) | **est. dynamic power, typ** |
|----------:|-----------:|----------------------------:|
| 1  | 180 k  | 4.4 mW (measured) |
| 2  | 267 k  | ~6.5 mW |
| 4  | 441 k  | ~10.7 mW |
| 8  | 788 k  | ~19.1 mW |

`P(N) ≈ 2.3 mW + 2.1 mW·N` (typ). **Estimate only**: assumes power ∝ cell count at
constant per-cell activity; real threads idle between appointments (lower) and
the Track-2 shared SRAM macro would cut the per-thread store power (lower still).
It bounds the order of magnitude — a few mW per added thread, ~20 mW at the N=8
8×4 target.

---

## Files

```
run_gl.sh                 orchestrator (bash 3.2-safe; per-step, best-effort)
lib/sanitize_models.py    sg13g2 model fixups for Icarus + SDF
lib/postprocess_sdf.py    collapse min::max -> late, strip zero INTERCONNECT
lib/edge_error.py         G6: pair uo_out edges from two VCDs, histogram error
tb/pe_g6_tb.v             G6/F7 output edge-train + VCD dump
tb/pe_e22_tb.v            E22 pad-delay envelope (UART-RX, injected PAD_NS/CAL_NS)
tb/pe_uart_gl_tb.v        E21 UART-RX checked via A4 pin read-back (gate-safe)
build/                    pe_gate.v, sanitized models, per-corner SDF, VCDs, vvp
logs/                     results.txt (summary) + per-step logs
```

## Honest limitations (summary)

1. **Cell-delay SDF only** — INTERCONNECT = 0, not a routed/post-PnR SDF.
2. **Program store is a behavioural macro** in GL sim (realistic + avoids gate
   X-pessimism on unwritten words); all other logic is real gates.
3. **Icarus does not model setup/hold** (`TIMINGCHECK` skipped) — timing margin is
   covered by the OpenSTA STA table in §1, not by the sim.
4. **Slow corner (1.08 V/125 °C) misses 50 MHz by 1.2 ns** in STA (sims still pass).
5. **F7 power is an activity-based estimate** (one workload, no routing); per-thread
   figures are first-order area-proportional projections.
6. **E22 pad delays are injected** (pads uncharacterised); the envelope is the
   protocol-level tolerance, not a measured pad number.
```
