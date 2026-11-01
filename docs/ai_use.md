# AI-use record (I4)

The Tiny Tapeout / Jane Street FAQ asks entrants to describe their use of AI. This is that
description, kept as an **honest, continuously-maintained log** — written from the start of
the work, not reconstructed at the end (ROADMAP checklist **I4**).

## The short version

PE-Chip is built by a **solo author working with AI coding agents.** The agents are a
force multiplier for a one-person team; they are not an authority. The governing rule:

> **Every AI-written artifact is held to exactly the same checks as everything else.**
> Nothing is trusted because an AI produced it. It must pass the formal proofs, the
> independent oracles, the lint / DRC / LVS sign-off, and the single-source-of-truth ISA
> rule — the same gates a human contribution would face. An agent's output is a *proposal*;
> the checks are what make it evidence.

This is the same discipline the whole project runs on (ROADMAP Rules): *"Nothing is 'done'
without a passing CI command; 'works on my machine' does not count,"* and *"Every bug found
gets a regression test before the fix merges."* AI authorship changes who writes the first
draft; it does not relax any gate.

## What the agents did

The kinds of work AI agents contributed, across the workstreams:

- **RTL generation via Hardcaml.** Agents wrote OCaml/Hardcaml that generates the
  sequencer, the 16-entry PIFO, the decoder and the whole-chip SoC. All RTL still flows
  from the **single ISA definition** in `lib/isa` — agents are not permitted to hand-write
  a second copy of any encoding or timing (the single-source rule, enforced by `test/isaref`
  regenerating `docs/isa_reference.md` and asserting byte-equality).
- **Test and oracle authoring.** Agents wrote the emulator, the DSL, and the per-protocol
  **independent oracles** (decoders written from the spec, not shared with the generator) so
  that a shared coding mistake cannot hide a bug.
- **Formal / z3 proof scripts.** Agents authored the SMT and SymbiYosys/yosys proof
  harnesses (`formal/*.py`, yosys `sat`/`tempinduct` scripts) — wrap-safe time,
  atomic multi-pin appointments, backpressure no-loss, PIFO transition correctness,
  symbolic inverse, min-select.
- **Documentation.** Architecture notes, the evidence ledger, this record, the ISA
  reference generator, design notes.
- **EDA flow debugging.** Driving LibreLane / IHP CMOS5L to a clean GDS, diagnosing the
  SRAM PDN hookup, the KLayout-DRC CI config gate, and the two-phase-fetch SRAM-read bug.

## How AI output is verified (the gates it must clear)

No agent output is accepted on its say-so. It must pass whichever of these apply:

1. **Formal proofs** — z3 and yosys/SymbiYosys properties on the model and, where it exists,
   the generated RTL and its netlist.
2. **Independent oracles** — decoders and bus models written apart from the generator;
   fault injection confirms the oracles are discriminating, not vacuous.
3. **Lint / DRC / LVS sign-off** — the real Tiny Tapeout flow; a claim is physical only when
   the GDS is routed, LVS-0, KLayout-DRC-0, antenna-0, timing met.
4. **Single-source-of-truth ISA rule** — no hand-written second copy of encodings or timing;
   drift fails the docs build.
5. **CI, on a branch** — merged only through CI, so AI (or human) work cannot silently break
   the build; every bug gets a regression test before its fix merges.
6. **Claim-language rules (I5)** — every claim is labelled proven / tested / future with its
   scope; an AI-drafted claim stronger than its ledger entry is rewritten.

## Verification log

Append one row per **significant** AI-produced change. Keep it honest: record what the AI
produced *and* the concrete check that makes it trustworthy. Add new rows at the top.

**Template:** `| YYYY-MM-DD | area | what the AI produced | how it was verified |`

| date | area | what the AI produced | how it was verified |
|---|---|---|---|
| 2026-11-01 | CI / docs | A cluster of CI-wiring + documentation clauses in **new files only** (no `src/`/`lib/` touched): public bug log (E20 `docs/bug_log.md`), pin/external-parts map (C10 `docs/pin_external_parts.md`), pinned reproducible-env spec (I2 `Dockerfile` + `flake.nix` + `tools/repro.sh`), a per-example `compile==interp` proof obligation (E10 `test/compile_smt/`), an I2C SDA/SCL capture + sigrok i2c oracle (E12 `test/sigrok/gen_i2c_capture.py` + `run_sigrok_i2c.sh`), a CI workflow running the host driver + sigrok + E10 (H1/E12/E10 `.github/workflows/integration.yml`), and USB-LS/10BASE-T fixed-function **estimates** appended to the G2 comparison. | Every artifact cleared a real gate before this entry: E10 discharged exhaustively over 256/256 payload bytes per example (`dune exec ./test/compile_smt/compile_smt.exe`, 1536 checks, 0 mismatches); the I2C capture decodes to address `0x48` under the **independent** sigrok `i2c` decoder; `bash tools/repro.sh` runs the fast suite green (11 PASS / 0 FAIL) — E10 + DSL + execsim + fuzz + isaref + 4 z3 proofs + 2 sigrok oracles; `bash host/run_host.sh` PASS (RX read-back `['0xa500','0x500','0xa000']`, `uo_out=0x3c`) via Verilator 5.044; workflows `bash -n`/structure-checked, `Dockerfile` passes `docker build --check`, `flake.nix` parses. The G2 USB-LS/Eth figures are labelled **estimate** (scaled from the measured UART + cross-checked vs published open-source gate counts), not measured. E20 bug classes and the single-source-ISA rule were preserved (no encoding hand-copied; `test/isaref` still green). |
| 2026-10-31 | docs | Silicon bring-up plan (`docs/bringup_plan.md`) and this AI-use record (H6/I4) | Each bring-up step cited to an existing testbench (`rtl/pe_soc_reprog_tb.v`, `test/` cocotb, `test/bidir`, etc.) or explicitly marked as awaiting a named checklist feature; no new claims beyond the evidence ledger (I5). |
| 2026-10-31 | verification | Symbolic inverse proof `formal/inverse_symbolic.py` (E8) | z3 with payload a **free bit-vector** — 164 proofs (UART 50 combos, SPI 32 combos), plus a negative control confirming non-vacuity; closes the "exhaustive, not symbolic" limit. |
| (ongoing) | verification | Provably-inverse emit/recognize suite + unique-waveform (B2) | `test/bidir` checks `decode(emit x)=x` and `emit` injective **exhaustively over each protocol's full payload domain** — 8 protocols, 69,136 payloads, all pass (incl. DShot's full 16-bit domain). |
| (ongoing) | toolchain | Static schedulability certifier (`test/schedcert`, A2/B3) | Uses the sequencer's real two-phase-fetch timing model; certifies `e[k] ≤ f[k]` per appointment (UART 432-clock slack, SPI 8), and **catches** a non-schedulable program (−60 slack) — discriminating, not vacuous. |
| (ongoing) | RTL / exec-spec | Reactive-rebase fix in `lib/seq/seq.ml` — `now` now advances through a `WAITPIN` stall | Bug **found** via the execution spec (model/RTL absolute-time disagreement that stranded a post-wait appointment), **fixed**, and **regression-tested**: `test/execsim` now compares absolute fire-times across a `WAITPIN` in RTL↔emulator lockstep. |
| (ongoing) | physical | Whole-chip GDS through the real TT flow (`src/pe_soc.v`, F1) | LibreLane / IHP CMOS5L, 3×4 tiles: 0 detailed-routing violations, LVS 0, KLayout DRC 0, antenna 0, setup +11.57 ns / hold +0.13 ns at 50 MHz; same design passes the load→run→`0x55` functional sim. |

Seed entries above are drawn from `docs/evidence.md`; newer work goes on top. The rule for
every entry is the project rule: **a passing check, named, or it is not done.**
