# Verification plan and traceability (E0)

> Checklist item **E0 (P0)**. This is the written plan that lists every requirement
> and the check(s) that cover it, as a requirement × check × status matrix, with no
> requirement left uncovered — uncovered ones are explicitly flagged as **GAP**.

## Method

Every requirement in this project maps to **at least one runnable check**. A requirement
is listed once, with the exact command or test artifact that exercises it, and a status:

- **CONFIRMED** — a passing command exists *today* and is backed by `docs/evidence.md`
  or a `dune`/`iverilog`/`yosys`/`make` target in the repo. We do not mark CONFIRMED on
  anyone's word.
- **PARTIAL** — a weaker form exists (a model instead of the generated RTL; one instance
  instead of the full matrix; wired-and-simulated but not proven; ad hoc instead of CI).
  The row names what exists and what is still missing.
- **GAP** — no check exists yet. These are collected in the "Uncovered requirements"
  section so remaining verification work is visible at a glance.

Requirement IDs reuse the ROADMAP World-Tier Checklist IDs (`A1…I6`), the
`execution_spec.md` policy clauses (`SPEC-§1…§10`), and the FAQ judging criteria
(`FAQ-*`). Status marks were cross-checked against `docs/evidence.md`; where the ROADMAP
and the evidence ledger differ, the ledger wins and the discrepancy is noted.

Toolchain to run a check: `export PATH=_opam/bin:$PATH` (OCaml) and
`source local-flow/env.sh` (EDA). Run the whole OCaml suite with `dune runtest`. z3
scripts need `pip install z3-solver`; yosys/librelane need the EDA environment.

## Traceability matrix

### Workstream A — architecture v2

| ID | Requirement (one line) | Covering check(s) | Status |
|----|------------------------|-------------------|--------|
| A1 | Wrap-safe time: correct firing across counter wraparound | `python3 formal/wrap_safe_time_z3.py` (RFC-1982 serial-number proof) + `docs/wrap_safe_time.md` | PARTIAL — proof script drafted but **untracked, not in CI, not in evidence.md**, and no 20 ms servo / double-wrap sim; shipped RTL still does 16-bit absolute compare |
| A2 | Atomic multi-pin appointments (time, pin mask, values, drive mode) | — | GAP — appointments are a 3-tuple `(key,pin,val)`, one-per-cycle (SPEC-§5) |
| A3 | Input appointments: timed sample + edge-timestamp capture through the queue | — | GAP — inputs read only via `WAITPIN`/`BRPIN`, point-in-time (SPEC-§6/§10) |
| A4 | Receive path to host: RX FIFO readable over host SPI, overflow flag | — | GAP |
| A5 | Backpressure: stall on full queue, high-water mark | `make -C test` / `rtl/pe_soc_tb.v` (q_ready←free_found wired, sim emits 0x55) | PARTIAL — wired + simulated; no formal no-loss proof, not in certifier |
| A6 | Input synchronization: 2-flop synchronizers, documented latency constant | — | GAP — SPEC-§10: protocol inputs read combinationally, unsynchronized |
| A7 | Reset and reload to known state from any initial flop values | `iverilog rtl/pe_soc_reprog_tb.v` (0x55→0xA5 reload) | PARTIAL — reload demo works; no symbolic-init reset proof (see E3), memory powers up X |
| A8 | Hardware threads: N contexts, pin-ownership mask, queue quota | — | GAP — headline concurrency primitive; blocks B4/C9/E7 |
| A9 | Programmable primitives (generic LFSR/CRC, bit-stuff, line coder) | `dune exec ./test/breadth2/breadth2_test.exe` (CAN bit-stuffing, biphase) | PARTIAL — a transform pipeline exists; generic units not proven across USB/Eth/CAN/1-Wire/SENT |
| A10 | Minimal parsing datapath (compare/branch on data, packet buffer) | — | GAP |
| A11 | Read-while-drive: compare driven vs sampled pin each bit | — | GAP |
| A12 | Clock target closing the hardest protocol with margin | post-route STA (see F3) at 50 MHz | PARTIAL — 50 MHz documented; 100 MHz for 10BASE-T not attempted |
| A13 | Telemetry: per-thread late/high-water/overflow/arb-loss counters | sticky `late` flag in `src/pe_soc.v` (evidence: reactive-rebase section) | PARTIAL — one sticky flag; not readable over host, no per-thread counters, no test |
| A14 | 8×4 upgrade path decision recorded | — | GAP (depends on G3) |
| A15 | Sub-cycle output timing (DDR/delay-tap) | — | GAP |
| A16 | ISA v2 freeze (all ISA-changing A-items merged, tagged) | — | GAP — gated by A1–A11 |

### Workstream B — the novelty stack

| ID | Requirement (one line) | Covering check(s) | Status |
|----|------------------------|-------------------|--------|
| B1 | Timing as data, both directions (inputs as timestamped events) | `dune exec ./test/infer/infer_test.exe` (baud inference), `dune exec ./test/recognize/recognize_test.exe` | PARTIAL — baud inference + SPI recognizer from live reads; inputs not timestamped through queue (A3); no 10BASE-T clock recovery |
| B2 | One spec, two firmwares, one chip (emitter + recognizer) | `dune exec ./test/bidir/bidir_test.exe` (exhaustive 69,136 payloads), `python3 formal/inverse_symbolic.py`, `dune exec ./test/execsim/execsim.exe` (recognizer through real sequencer) | PARTIAL — single context, clocked protocol; not concurrent threads over looped-back pins in whole-chip RTL + netlist, no hand-written recognizers removed |
| B3 | Certified timing in the toolchain (assembler refuses unschedulable firmware) | `dune exec ./test/schedcert/schedcert.exe` (UART 432-clk slack, catches −60) | PARTIAL — certifier exists but not wired into assembler, no thread/quota model |
| B4 | Provable temporal isolation (non-interference between threads) | — | GAP — depends on A8; headline concurrency result |
| B5 | Firmware-calibrated pad skew | — | GAP |
| B6 | Built-in self-test of any protocol via loopback | — | GAP |
| B7 | Timing diagram (WaveDrom) in, firmware out | — | GAP |
| B8 | On-chip protocol bridge (e.g. UART↔SPI) | — | GAP |
| B9 | Deterministic replay (cycle-exact record/replay) | — | GAP |
| B10 | Expressiveness result (protocol class + counterexamples) | — | GAP |

### Workstream C — protocols, roles and concurrency

| ID | Requirement (one line) | Covering check(s) | Status |
|----|------------------------|-------------------|--------|
| C1 | UART complete (full baud/data/parity/stop matrix, both roles, flow control) | `dune exec ./test/emu/emu_demo.exe`, `dune exec ./test/dsl/dsl_test.exe`, `dune exec ./test/infer/infer_test.exe` | PARTIAL — TX+RX + baud inference; full matrix / RTS-CTS not in CI, no third-party model |
| C2 | SPI complete (modes 0–3, MSB/LSB, 8–32b, multi-CS, both roles) | `dune exec ./test/emu/emu_demo.exe`, `dune exec ./test/recognize/recognize_test.exe` | PARTIAL — controller only; full mode matrix + target role missing, no third-party model |
| C3 | I2C complete (100/400 kHz, both roles, 7/10-bit, stretch, arb) | `dune exec ./test/emu/emu_demo.exe`, `dune exec ./test/execsim/execsim.exe` (clock-stretch +60, ACK/NACK branch) | PARTIAL — controller + stretch + ACK branch; roles/speeds/arb incomplete, no third-party model |
| C4 | Quad SPI and SMBus (PEC) | — | GAP |
| C5 | Low-speed USB device on chip | — | GAP (stretch) |
| C6 | 10BASE-T on chip | — | GAP (stretch) |
| C7 | Breadth to 40+ protocols in 8+ families | `dune exec ./test/breadth/breadth_test.exe` (16), `./test/breadth2/breadth2_test.exe` (9), `./test/protocols/protocols_test.exe` (4), `./test/emu/emu_demo.exe` (3) = **33** | PARTIAL — 33 of 40+, each with an independent oracle; ~7 more + CAN arb/PS2 host remain |
| C8 | Role matrix: every protocol with controller/target supports both | — | GAP — no generated protocol × role × status table |
| C9 | Concurrency demonstrations (UART+SPI+I2C, then four at max rate) | — | GAP — depends on A8/B4 |
| C10 | Pin and Pmod map, external parts per protocol | `info.yaml` (pinout) | PARTIAL — pinout exists; no per-protocol external-parts table |

### Workstream D — toolchain and the flexibility proof

| ID | Requirement (one line) | Covering check(s) | Status |
|----|------------------------|-------------------|--------|
| D1 | Complete toolchain (DSL/compiler/assembler/disassembler/linker, one tool) | `dune exec ./test/isa/isa_test.exe`, `./test/dsl/dsl_test.exe`, `./test/schedcert/schedcert.exe` | PARTIAL — pieces exist separately; no unified source→certified-image command |
| D2 | Generated ISA reference from the single definition | `dune exec ./test/isaref/isaref_test.exe` (regenerates `docs/isa_reference.md`, asserts byte-equality) | **CONFIRMED** |
| D3 | Blind held-out protocol trial (≥10, separate team, post-freeze) | `dune runtest ./test/sealed` (one SHA-256-sealed Manchester protocol) | PARTIAL — one hash-sealed protocol; not the 10-protocol separate-team trial |
| D4 | Hostile protocol set (DHT22, joybus, SIRC, …) | — | GAP |
| D5 | Certified example library (every protocol: example + certifier + oracle) | `./test/breadth` + `./test/protocols` (oracles) + `./test/schedcert` | PARTIAL — examples + oracles exist; certifier not wired per example |
| D6 | Debugger and trace views (single-step, queue view, VCD→source) | `dune exec ./test/emu/emu_demo.exe` (writes VCDs) | PARTIAL — VCD output only; no stepper/queue view/usability test |
| D7 | Browser playground (emulator→JS) | — | GAP |
| D8 | Editor support (DSL highlighting + inline certifier) | — | GAP |

### Workstream E — verification

| ID | Requirement (one line) | Covering check(s) | Status |
|----|------------------------|-------------------|--------|
| E0 | Verification plan and traceability matrix, no requirement uncovered | **this document** (`docs/verification_plan.md`) | PARTIAL — manual seed exists; not yet CI-generated (see I1) |
| E1 | End-to-end timely delivery proven on generated Verilog | `python3 formal/timely_z3.py` (model, all k) + `./test/schedcert` (per-firmware) | PARTIAL — model + per-firmware discharge; not unbounded on generated Verilog |
| E2 | Queue correctness, unbounded, on RTL | `python3 formal/pifo_z3.py` (N=16 transition proof), `yosys … queue_inv` (k-induction), `iverilog formal/pifo_diff_tb.v src/pifo.v` (20k-op diff) | PARTIAL — proven on z3 model + differential on RTL/netlist; not unbounded formal on the RTL itself |
| E3 | Reset from any (symbolic) state reaches defined state in bounded cycles | — | GAP — depends on A7 |
| E4 | Progress / no deadlock (liveness with fairness) on RTL | — | GAP |
| E5 | Decoder equals ISA for every v2 instruction | `dune exec ./test/cosim/cosim.exe` (functor equivalence, 20k random words) | PARTIAL — v1 only; v2 instructions do not exist yet |
| E6 | Formal equivalence RTL = post-synth = post-route netlist | `yosys miter -equiv + sat -tempinduct` on `queue_inv`; `formal/pifo_diff_tb.v` (20k diff) | PARTIAL — induction on queue_inv + differential on full PIFO; full EQY not run |
| E7 | Temporal-isolation proof (self-composition) on RTL | — | GAP — depends on A8/B4 |
| E8 | Symbolic inverse (decode∘emit=id, injective) for parametric families | `python3 formal/inverse_symbolic.py` (164 proofs, UART+SPI, negative control) | **CONFIRMED** |
| E9 | Certifier soundness (accepted ⇒ RTL never late) | — | GAP |
| E10 | Compiler translation validation per compile (SMT obligation) | `dune exec ./test/dsl/dsl_test.exe` (`compile == interp`) | PARTIAL — equality tested, not per-compile SMT in CI |
| E11 | Third-party bus models (cocotb ext UART/SPI/I2C/Eth/USB), ≥2 oracles each | `make -C test/cocotbext` (UART), `make -C test/cocotbext -f Makefile.spi` (SPI), `make -C test/cocotbext -f Makefile.i2c` (I2C) | PARTIAL — UART (cocotbext-uart UartSink), SPI (cocotbext-spi SpiSlaveBase) and I2C (cocotbext-i2c I2cMemory) each now cross-checked on the real RTL by an outside-the-team decoder, a 2nd oracle alongside test/{test,spi_stress,i2c_stress}; Ethernet/USB models still GAP. See docs/e11_bus_model_oracles.md |
| E12 | sigrok decoding in CI for every VCD | — | GAP |
| E13 | Vendor device models (flash/EEPROM) as far end | — | GAP |
| E14 | Electrical behavior models (open-drain, pull-up, contention, J/K/SE0) | `dune exec ./test/protocols/protocols_test.exe` (1-Wire open-drain, Hi-Z) | PARTIAL — open-drain/Hi-Z in emulator; not USB/Eth/full set |
| E15 | Differential fuzzing (emulator/RTL/netlist), coverage-guided nightly | `./test/cosim` (20k), `formal/pifo_diff_tb.v` (20k), `./test/execsim` (lockstep) | PARTIAL — differential + lockstep exist; not coverage-guided nightly |
| E16 | Mutation score ≥95% (RTL mcy + oracles) | `dune exec ./test/mutation/mutation_test.exe` (17/17 waveform faults killed, 2/2 equiv survive) | PARTIAL — waveform-level only; RTL `mcy` not run |
| E17 | Coverage closure (line/toggle/FSM/functional) | — | GAP |
| E18 | Receiver robustness (glitches/runts/wrong baud) | — | GAP |
| E19 | Metastability injection (one-cycle synchronizer latency) | — | GAP |
| E20 | Red team and public bug log | `dune exec ./test/execsim/execsim.exe` (reactive-rebase regression) | PARTIAL — bugs found/fixed with regression tests; no public bug log / separate team |
| E21 | SDF gate-level simulation at all three corners | `make -C test GATES=yes` (functional GL only) | GAP — no SDF back-annotation yet |
| E22 | Pad-delay envelope sweep in GL sim | — | GAP |

### Workstream F — physical design and sign-off

| ID | Requirement (one line) | Covering check(s) | Status |
|----|------------------------|-------------------|--------|
| F1 | GDS on every merge (precheck/DRC/LVS/antenna), failing precheck blocks merge | `tt-gds-action` CI + `src/config.json` | PARTIAL — CI building; one config-gate failure fixed, no badge yet |
| F2 | Local hardening (scripted pinned local run of the same flow) | `python -m librelane … --pdk ihp-sg13cmos5l src/config_merged.json` | **CONFIRMED** (0 violations, LVS/DRC clean locally) |
| F3 | Multi-corner setup+hold STA incl. I/O paths | OpenSTA, 3 corners local (evidence: +11.57 ns setup / +0.13 ns hold @ 50 MHz) | PARTIAL — 3 corners clean; I/O paths uncharacterized (no pad data) |
| F4 | Clean clocking and reset (one domain, no gated clocks, sync reset release) | single-clock design; lint in CI | PARTIAL — single clock; CDC not formally checked |
| F5 | Fits 6×4, 8×4 config ready | 6×4 GDS, 17.6% util (evidence: COMPLETE CHIP row) | PARTIAL — fits 6×4 (submission is 3×4); 8×4 config not prepared |
| F6 | SRAM variant through TT CI | `src/prog_mem_sram.v`, prior 6×4 SRAM GDS (`docs/sram-solution.md`) | PARTIAL — macro placed/routed/LVS-clean locally; not through TT CI |
| F7 | Power estimate per protocol / thread count | — | GAP |
| F8 | Physical reports (utilization, congestion, area by block) in CI | produced locally | PARTIAL — local only; not generated in CI |
| F9 | Repo matches the TT template (`info.yaml`, pin docs, docs folder) | CI `docs` + `test` jobs pass | **CONFIRMED** |

### Workstream G — performance and evaluation

| ID | Requirement (one line) | Covering check(s) | Status |
|----|------------------------|-------------------|--------|
| G1 | Headline metrics as one generated table, each value linked to its command | scattered numbers in `docs/evidence.md` | PARTIAL — numbers exist; not one generated table |
| G2 | Cost of flexibility vs summed fixed-function cores | head-to-head vs 5 entrants' RTL in same flow (`docs/comparison.md`) | PARTIAL — entrant comparison done; summed fixed-function sum not done |
| G3 | Scaling study (queue depth × threads vs area/freq) | — | GAP |
| G4 | Area per concurrent protocol vs PIO-style | — | GAP |
| G5 | Reaction-latency benchmarks (USB turnaround, I2C stretch, SPI target) in GL | — | GAP |
| G6 | Timing-accuracy histograms per protocol | — | GAP |
| G7 | PIO baseline comparison | — | GAP |
| G8 | Frontier tests (full-speed USB, faster Ethernet) | — | GAP |
| G9 | Ablations (remove one design choice at a time) | ad hoc across evidence.md (two-phase fetch, `>=`, reactive rebase) | PARTIAL — each fix shown to matter ad hoc; not a systematic ablation |

### Workstream H — host, board readiness and demo

| ID | Requirement (one line) | Covering check(s) | Status |
|----|------------------------|-------------------|--------|
| H1 | Demo-board host driver, runs against Verilated chip in CI | — | GAP |
| H2 | PC host library and CLI (one command loads+runs every example) | SPI load driven from `test/test.py` (cocotb) | PARTIAL — load path exists in the test; no reusable PC CLI/library |
| H3 | Linux enumerates the chip over USB | — | GAP |
| H4 | Linux pings the chip over Ethernet | — | GAP |
| H5 | Pmod designs (KiCad schematics) | — | GAP |
| H6 | Silicon bring-up plan | — | GAP |
| H7 | Captures judges can open (sigrok session files) | — | GAP |
| H8 | Demo video | — | GAP |

### Workstream I — evidence, reproducibility and AI disclosure

| ID | Requirement (one line) | Covering check(s) | Status |
|----|------------------------|-------------------|--------|
| I1 | Generated evidence ledger (CI-generated, no-entry claim fails docs build) | `docs/evidence.md` (maintained by hand today) | PARTIAL — hand-maintained with commands; not CI-generated |
| I2 | One-command reproduction (pinned Nix/Docker) | `dune runtest` + `local-flow` (documented) | PARTIAL — documented; not a single pinned image |
| I3 | Verification dashboard (proofs/coverage/mutation/fuzzing/GDS) | — | GAP |
| I4 | AI-use record (which agents did what, how verified) | — | GAP — must be kept continuously, not reconstructed |
| I5 | Claim language rules (proven/tested/future, with scope) | reviewer pass over `evidence.md`/`comparison.md`/paper | PARTIAL — enforced by discipline throughout; no automated runnable gate |
| I6 | Outside review (TT/ARTIQ/PIO experts) | — | GAP |

### execution_spec.md policies (architecture requirements)

| ID | Policy (one line) | Covering check(s) | Status |
|----|-------------------|-------------------|--------|
| SPEC-§1 | Execution start / priming: `tb=0` aligned to first head, first deadline=0 | `test/test.py` + `rtl/pe_soc_tb.v` (UART 0x55 load→run) | **CONFIRMED** |
| SPEC-§2 | Late/overdue firing `tb >= head_key` + sticky `late` flag | `make -C test` (iverilog + cocotb chip sims, evidence: reactive-rebase section) | PARTIAL — fix wired + simulated; no formal no-strand proof (that is E1) |
| SPEC-§3 | Queue-full backpressure `q_ready ← free_found` (no silent drop) | `make -C test` chip sims (same as A5) | PARTIAL — wired + simulated; no formal no-loss proof |
| SPEC-§4 | Timestamp wrap: relative/serial-number comparison | `python3 formal/wrap_safe_time_z3.py` (drafted, untracked) | GAP — shipped RTL still 16-bit absolute compare (~1.31 ms horizon); fix proven in an **uncommitted** script only |
| SPEC-§5 | Equal-timestamp semantics (no loss; near-atomic vs multi-pop) | fixed by §2 `>=` rule | PARTIAL — loss fixed by overdue rule; no dedicated equal-timestamp test, no atomic multi-pop |
| SPEC-§6 | Synchronous read / scheduled sampling by reactive instruction | `dune exec ./test/sampling/sampling_test.exe` (offset decode 0x5A vs 0xB4) | **CONFIRMED** (narrow: point-in-time, documented limits) |
| SPEC-§7 | Reactive rebase `now ← tb` (model/RTL agree on absolute time across a wait) | `dune exec ./test/execsim/execsim.exe` (reactive lockstep, absolute fire-times) | **CONFIRMED** (bug found, fixed, regression-tested) |
| SPEC-§8 | Reset / abort to defined state (seq/queue/integration) | `iverilog rtl/pe_soc_reprog_tb.v` (reload after deselect) | PARTIAL — reset of seq/queue/integration defined + tested; GAP1 (pins reset LOW, never HiZ) and GAP2 (program memory unreset, powers up X) open |
| SPEC-§9 | Config binds at enqueue; queued appointments are immutable snapshots | `dune exec ./test/execsim/execsim.exe` (mixed program: config + shifts) | PARTIAL — invariant holds by construction and is documented; not formally proven |
| SPEC-§10 | External edge observation: synchronizer + published pulse/capture limits | — | GAP — inputs read combinationally, unsynchronized (= A6) |

### FAQ judging criteria

| ID | Criterion (one line) | Covering check(s) | Status |
|----|----------------------|-------------------|--------|
| FAQ-Flexibility | Reprogrammed for protocols it was not designed for | `dune runtest ./test/sealed`, `iverilog rtl/pe_soc_reprog_tb.v`, `./test/infer` | PARTIAL — one sealed held-out protocol + chip-level reload; not the 10-protocol separate-team blind trial (D3) |
| FAQ-Protocols | Which protocols are demonstrated | `./test/emu`, `./test/breadth`, `./test/breadth2`, `./test/protocols` (33 total) | PARTIAL — 33 in sim; USB/10BASE-T not on chip, roles incomplete |
| FAQ-Unique | Anything unique the architecture makes possible (timing as data both ways) | `./test/bidir`, `./test/recognize`, `python3 formal/inverse_symbolic.py` | PARTIAL — demonstrated single-context; concurrency/isolation (B4) and both-direction clock recovery (B1) pending |
| FAQ-Design&Verified | How it was designed and verified (proofs on real RTL, oracles) | `formal/*` + `./test/*` (this whole matrix) | PARTIAL — strong model + per-firmware + differential evidence; unbounded RTL proofs (E1–E4) and outside oracles (E11) pending |
| FAQ-Concurrency&Roles | Concurrency and controller/target roles | — | GAP — no hardware threads (A8), no role matrix (C8), no concurrency demo (C9) |
| FAQ-USB&Ethernet | More of USB/Ethernet on chip | — | GAP — C5/C6 not started |
| FAQ-Deliverables | Required deliverables (repo, RTL, tests, GDS, docs, toolchain, verification write-up, AI-use) | `F9`, `F1`, `docs/*`, `D2`, this document | PARTIAL — repo/RTL/tests/docs/ISA ref present; GDS CI building, verification write-up = this E0, AI-use record (I4) missing |

## Uncovered requirements (gaps)

Requirements with **no check yet** (status GAP). These are the open verification front.

**P0 gaps (must close before the entry is top-tier):**

- **A2** atomic multi-pin appointments
- **A3** input appointments (timed sample + edge timestamp)
- **A4** receive path to host (RX FIFO)
- **A6** input synchronization (= SPEC-§10)
- **A8** hardware threads — blocks B4, C9, E7, FAQ-Concurrency
- **A16** ISA v2 freeze
- **C8** role matrix · **C9** concurrency demonstrations
- **E3** reset-from-any-state proof · **E4** progress/liveness proof
- **E11** third-party bus models (≥2 independent oracles) · **E12** sigrok in CI · **E13** vendor device models
- **E17** coverage closure · **E21** SDF gate-level sim · **E22** pad-delay envelope
- **G5** reaction-latency benchmarks
- **H1** demo-board host driver
- **I3** verification dashboard · **I4** AI-use record
- **SPEC-§4** timestamp wrap (proof exists only in an uncommitted script) · **SPEC-§10** input synchronizer
- **FAQ-Concurrency&Roles**, **FAQ-USB&Ethernet**

**P1 gaps:** A10, A11, A14, A15, B4, B5, B6, B7, B8, C4, C5, C6, D4, D7, E7, E9, E18, E19, F7, G3, G4, G6, G7, G8, H3, H4, H5, H6, H7, H8, I6.

**P2 gaps:** A15, B9, B10, D8.

(Several P1/P2 IDs that change the ISA, e.g. B4/E7, are blocked on the P0 A8 hardware-threads work.)

## Status summary

| Status | Count |
|--------|-------|
| CONFIRMED | 7 |
| PARTIAL | 50 |
| GAP | 59 |
| **Total requirements catalogued** | **116** |

(116 = 99 ROADMAP checklist items A1–I6, + 10 `execution_spec.md` policy clauses, + 7 FAQ
judging criteria. CONFIRMED items: D2, E8, F2, F9, SPEC-§1, SPEC-§6, SPEC-§7.)

## Relationship to the CI-generated version (I1 / E0)

This file is the **intended hand-written seed** for the eventual CI-generated matrix called
for by **E0** ("a *generated* requirement × check × status matrix") and **I1** ("the evidence
ledger is generated by CI, never edited by hand"). Until that generator exists, this document
is maintained by hand and is itself only PARTIAL against E0.

How it should be regenerated once the generator exists:

1. Treat the ROADMAP "Done when" lines, the `execution_spec.md` policy clauses, and the FAQ
   criteria as the requirement source (one row each). Parse their IDs directly from those files.
2. Treat each `dune` test name, each `formal/*` script, each `rtl/*_tb.v`, and each
   `make -C test` / librelane target as a *check*, tagged (in a manifest or test docstring)
   with the requirement IDs it covers.
3. Derive status from CI results, not prose: **CONFIRMED** iff the covering check passed in
   the latest CI run; **PARTIAL** iff only a weaker-scope check passed (model vs RTL, subset
   vs full matrix) per its tag; **GAP** iff no check claims the ID.
4. Fail the `docs` build if any requirement ID has zero covering checks *and is not explicitly
   listed as a known gap here* — so a new requirement cannot be added without either a check
   or an acknowledged gap (this is the E0 "no requirement uncovered" gate, and the I1
   "no claim without a ledger entry" gate, unified).

Cross-check discipline: a row may be marked CONFIRMED only if a corresponding entry exists in
`docs/evidence.md` or a passing repo check backs it. Where the ROADMAP shows ✅ but no runnable
command exists (e.g. **I5**, a manual reviewer pass), this plan downgrades it to PARTIAL.
