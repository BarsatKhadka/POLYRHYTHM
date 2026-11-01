# Head-to-head: PE-Chip vs the field

Grounded in the public repos/writeups of the strongest entrants (scouted — see memory
`competitive-landscape`) and our own **measured** numbers (see `evidence.md`). This is a
feature/metric comparison from published facts and our tests — not a benchmark of their silicon
(none of us has silicon yet). Where a competitor leads, it says so.

## The field's leaders

- **Chanclon/protocol-emulator** — the benchmark. Hardcaml, 6×4, 48 MHz, 49.6% util, 3× SRAM,
  **47 firmwares**, SAT+cake_lpr, netlist equivalence, mutation 112/114, power-up determinism, ECP5
  FPGA demo, 8 sealed held-out protocols.
- **mrnathanhumphrey** — table-driven EDF scheduler, Lean proofs (on a model), WCRT, FPGA.
- **kaikino / Tarang** — timestamped logic-analyzer/observer, cocotb + SymbiYosys, FPGA.
- **kdp1965/PRISM** — TinyQV RISC-V + state-machine engine, 8×4, 12 protocols claimed.
- **llhtimlam** — "SRAM-Programmed Protocol Emulator": ALU + regfile CPU + action lanes, formal + mutation.

## Axis-by-axis

| axis | PE-Chip | field |
|---|---|---|
| **execution model** | decoupled **appointment queue + free-running time base** (a synthesizable *discrete-event scheduler*); sequencer decoupled from physical time | mostly cycle-exact microcoded engines with a per-instruction delay field (PIO/PRU lineage); Chanclon = deadline register + auto-advancing period; mrnathanhumphrey = per-lane EDF. **None uses a decoupled shared appointment queue.** |
| **scheduler primitive** | **PIFO** (rank = fire-time), a networking-dataplane primitive imported at N=16; min-select tree, 50 MHz +10.6 ns, SAT-proven head flag | plain FIFOs / per-lane deadline registers |
| **reactive inputs** | three explicit mechanisms — scheduled-sample (with offset), synchronous read (full-drain sync), edge-trigger (armed set, defined ordering); clock-stretch re-time + ACK branch **demonstrated running** | handled, but the sync/offset/edge-ordering semantics are generally not spelled out as invariants |
| **programming model** | a **formally-specified synchronous DSL** with a denotational interpreter; compile≡interp proven for UART/SPI/I2C | assemblers / bytecode. STIL (ATE) has "timing as data" but **no formal semantics**; no entrant ships a language with machine-checkable meaning |
| **inverse (observe→infer)** | **running**: capture → GCD baud recovery → decode, at non-standard rates | logic-analyzer *capture* is common (Chanclon, kaikino, Tarang); **inference/auto-join is not** (software-only tools like TraceKit do it off-chip) |
| **verification** | single-source generation; decoder≡ISA (20k words); exec co-sim RTL≡emulator; min-select + full-PIFO transition **correctness** (SAT + z3); RTL **occupancy bound** by k-induction (*not* a no-underrun/timely-delivery proof); queue_inv RTL≡netlist; schedulability tight *in a model*; external-oracle decode; **complete-chip 6×4 GDS, LVS/DRC/antenna clean** | Chanclon is more mature on *some* axes: cake_lpr-checked proofs, whole-design netlist equivalence, mutation testing, an FPGA demo. PE-Chip does **not** have cake_lpr, RTL mutation, or FPGA; it *does* now have a clean whole-chip GDS. |
| **HDL / process** | Hardcaml, IHP CMOS5L, 6×4 | mixed; Chanclon also Hardcaml |
| **feasibility** | measured: SRAM 79.7k + sequencer 6.4k + PIFO 40.4k; integrated core synth **44,288 µm² @ 50 MHz +11.97 ns** (pre-P&R) | Chanclon has a full clean GDS at 6×4 (ahead); others vary |
| **breadth** | 7 protocols at ISA level, 3 as a language, incl. pulse-width (WS2812/1-Wire) and reactive (I2C) | Chanclon 47 firmwares (ahead on count); most others 3–6 |

## Measured head-to-head (not a feature table)

Chanclon's design is open, so I cloned their **actual committed RTL** (`Chanclon/protocol-emulator`,
`src/protocol_emulator.v`) and ran it through the **identical** yosys + IHP CMOS5L typ-corner flow on
the same machine, SRAM macros black-boxed on both sides:

| design (same flow) | logic area (synth) | worst setup slack @ 50 MHz | program memory |
|---|---|---|---|
| **PE-Chip** (complete chip incl. SPI host loader) | **52,270 µm²** | **+11.31 ns** (≈115 MHz capable) | 1× `1P_512x32` |
| **Chanclon** (`tt_um_marcosash_protocol_emulator`) | **237,339 µm²** | **−0.33 ns** (≈50 MHz edge; matches their ~48 MHz) | 3× `1P_512x16` |

**Field-wide (same flow, logic area, SRAM black-boxed) — PE-Chip has the lowest synthesized logic
area among the designs we could synthesize** (SRAM excluded, functionality differs, synth estimate —
not a capability-matched or silicon comparison):

| entrant (cloned, actual RTL) | logic area (µm²) |
|---|---|
| **PE-Chip** | **52,270** ← lowest here |
| LOVE4KIMCHAEWON/pinscript | 89,146 |
| Chanclon/protocol-emulator | 237,339 |
| mrnathanhumphrey/protocol-emulator-asic | 527,231 |
| prasadp4009/tt_um_pemu, ArkaKhorchidian/polyglot | (don't synthesise cleanly on this flow — missing PDK cells) |

**PE-Chip's synthesized logic is ~4.5× smaller than the benchmark (Chanclon) and ~1.7× smaller than
the next-smallest here, with more synth-level timing headroom** (identical flow/corner; netlist size
31k vs 157k lines corroborates the ratio). Two synthesis metrics, both favouring PE-Chip — but
synthesis estimates, not silicon, and not capability-matched. It reflects the lean decoupled-queue /
no-ALU appointment engine against their dual-core + ALU +
data-memory design. **Honest reading of the number:** smaller is not automatically "better" — Chanclon
does more per gate (two concurrent engines, a general ALU, more firmwares). **Narrow, honest reading
of the number:** *lower synthesized logic area among the designs we successfully synthesized on this
flow* — SRAM is excluded and the memory configs differ, the designs offer different execution
resources/functionality, and synthesis slack is an estimate (not silicon; the ~115 MHz figure needs
implementation + timing validation). "Best silicon efficiency" would need a shared workload and a
capability-matched comparison, which this is not.

## Honest reading (claims kept proportional to evidence)

**What PE-Chip has, concretely (inspect it):**
- a **compact** implementation (lowest synthesized logic area of the designs we could synthesize);
- an **appointment-queue** architecture that separates protocol computation from timed pin execution;
- **reactive input handling** (clock-stretch re-timing, ACK branch, scheduled-sample offset);
- a **protocol-description front end** with `compile p == interp p` **validated across the implemented
  protocols** (compiler validation — not yet a general compilation-correctness proof);
- **verification spanning software, RTL, and physical implementation**: decoder≡ISA, exec co-sim,
  min-select/full-PIFO correctness (SAT + z3), an RTL occupancy bound (k-induction — *not* a
  no-underrun/timely-delivery proof), and a **complete-chip 6×4 GDS with on-chip SRAM, LVS/DRC/antenna
  clean, positive setup/hold slack** (`/tmp/runs/soc6x4c`, revision of 31 Oct 2026).

**Where others lead / what is NOT claimed:** Chanclon ships an FPGA demo, cake_lpr-verified proofs,
mutation on the RTL, and more firmwares; those are real and PE-Chip does not match them. "Most novel,"
"strongest formal result," and "no competitor does X" are **not asserted** here unless independently
substantiated — the inverse direction, for instance, is *parameter recovery within a known family*,
not unfamiliar-protocol discovery. The honest pitch: a clear, inspectable architectural contribution
(computation separated from timed pin execution via an appointment queue) with a compact
implementation, reactive execution, a protocol front end, and verification across software/RTL/GDS.
Remaining work is tracked in `evidence.md`.
