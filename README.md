# TEMPO — a protocol-emulator ASIC

> **Official name: TEMPO — Timed Event Machine for Protocol Operations.**
> (The git repo and some older prose call it "PE-Chip"; that remains the
> working/repo name, but **TEMPO** is the official name of the project.)

A tiny machine whose instruction set is built for **reading pins, writing pins, and
hitting timing exactly** — on the principle that **timing is data, in both directions**.
Single-source ISA → emulator → DSL → Hardcaml sequencer + 16-entry appointment queue
(PIFO) → whole-chip SoC, hardened through the real Tiny Tapeout / IHP CMOS5L flow.
Built in Hardcaml (OCaml) for the Jane Street / Tiny Tapeout challenge.

## Start here

| Document | What it is |
|---|---|
| [`paper/pe_chip.pdf`](paper/pe_chip.pdf) ([`.tex`](paper/pe_chip.tex)) | The write-up: architecture, novelty, verification, results |
| [`ROADMAP.md`](ROADMAP.md) | World-Tier checklist (A1–I6) — the authoritative forward tracker, with per-item status ✅/🟡/⬜ |
| [`docs/verification_dashboard.md`](docs/verification_dashboard.md) | **Verification dashboard** (I3) — proofs / differential / coverage / mutation / oracles / GDS, every number traced to the command that produced it |
| [`docs/verification_plan.md`](docs/verification_plan.md) | Requirement × check × status traceability plan (E0) |
| [`docs/timing_gate.md`](docs/timing_gate.md) | Required per-corner routed timing gate, raw evidence and regression controls |
| [`docs/architecture.md`](docs/architecture.md) · [`docs/isa_reference.md`](docs/isa_reference.md) | Architecture and the generated ISA reference |
| [`docs/evidence.md`](docs/evidence.md) | Evidence ledger — every claim backed by a runnable command |

### CI-generated docs (drift-guarded)

These are produced by `tools/ci/*` from live commands and kept honest by the
[`docs-generate`](.github/workflows/docs.yml) workflow, which regenerates them and
**fails the build if a committed copy is stale**:

| Generated doc | Generator | Checklist |
|---|---|---|
| [`docs/verification_matrix.md`](docs/verification_matrix.md) | `tools/ci/gen_reqmatrix.sh` | E0 |
| [`docs/metrics_generated.md`](docs/metrics_generated.md) | `tools/ci/gen_metrics.sh` | G1 |
| [`docs/area_by_block.md`](docs/area_by_block.md) | `tools/ci/gen_area.sh` | F8 |
| [`docs/role_matrix_generated.md`](docs/role_matrix_generated.md) | `tools/ci/gen_rolematrix.sh` | C8 |
| [`docs/evidence_generated.md`](docs/evidence_generated.md) | `tools/ci/gen_evidence.sh` | I1 |
| [`docs/verification_dashboard.md`](docs/verification_dashboard.md) | `tools/dashboard/gen_dashboard.sh` | I3 |

## Reproduce

```sh
# OCaml toolchain (emulator, DSL, sequencer, tests, fast generators)
export PATH=_opam/bin:$PATH
dune build @runtest          # whole OCaml suite: ISA, DSL, differential, oracles, ...

# EDA toolchain (yosys / OpenSTA / LibreLane / iverilog — for GDS + the formal rows)
source local-flow/env.sh

# Regenerate the verification dashboard (fast artifacts live, EDA rows last-known/CI)
bash tools/dashboard/gen_dashboard.sh    # -> docs/verification_dashboard.md

# Regenerate the CI-maintained docs (same commands CI runs)
bash tools/ci/gen_reqmatrix.sh           # E0  docs/verification_matrix.md
bash tools/ci/gen_metrics.sh             # G1  docs/metrics_generated.md
bash tools/ci/gen_area.sh                # F8  docs/area_by_block.md   (--live for yosys sanity check)
bash tools/ci/gen_rolematrix.sh          # C8  docs/role_matrix_generated.md
bash tools/ci/gen_evidence.sh            # I1  docs/evidence_generated.md (runs each claim live)
```

Each generator's header documents exactly what it runs, what it pins (the slow EDA
numbers, labelled "last harden"), and how to refresh. **measured** = from a
synthesis/STA/GDS run or a passing test; **derived** = follows from the datapath.

## Layout

- `lib/` — single-source ISA, emulator, DSL, Hardcaml sequencer (`lib/seq`)
- `rtl/` · `src/` — Hardcaml RTL and the generated Verilog + the SoC top (`src/pe_soc.v`)
- `formal/` — z3 proofs and the yosys/iverilog formal + mutation + reset scripts
- `test/` — OCaml test suites (differential, oracles, coverage, breadth) + the cocotb harness
- `tools/` — doc generators (`ci/`, `dashboard/`), WaveDrom→firmware, ISA-doc, captures
- `docs/` — architecture, verification, evidence, metrics
- `.github/workflows/` — `test`, `docs`, `gds` (Tiny Tapeout), and `docs-generate` (this repo's drift guard)

## Status

The single-thread submission targets 50 MHz at 4×4 tiles. Earlier hardens passed
physical checks, but routed timing failed at some PVT corners; the PIFO head is now
pipelined and needs a fresh routed measurement. The required
[`timing_signoff` job](docs/timing_gate.md) checks every corner independently of GDS
generation. See [`ROADMAP.md`](ROADMAP.md) for capability status and remaining work.
