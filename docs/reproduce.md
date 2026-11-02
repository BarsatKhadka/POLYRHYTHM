# Reproducing PE-Chip / TEMPO (checklist I2)

**One command, every tool version pinned.** This page is the honest contract for
checklist item **I2: one-command reproduction**. It describes the single
entrypoint, the two pinned environments (Docker and Nix), the exact versions
(cross-checked against the machine this evidence was produced on), and the
honest scope split between the fast **core suite** and the heavy **RTL→GDS
layer**.

---

## The one command

From a clean checkout of the repo, in a pinned environment:

```bash
./reproduce.sh
```

`reproduce.sh` (repo root) delegates to `tools/repro.sh` and wraps it with a
wall-clock timing summary, because I2 asks the runner to *report the time*.

**What it reproduces (the core, EDA-free suite):**

| Artifact | Command (inside `reproduce.sh`) | Claim |
|---|---|---|
| E10 compile==interp obligation | `dune exec ./test/compile_smt/compile_smt.exe` | per-example compiler == interpreter |
| DSL across protocol classes | `dune exec ./test/dsl/dsl_test.exe` | DSL compile==interp |
| Real RTL sequencer == emulator | `dune exec ./test/execsim/execsim.exe` | Hardcaml RTL == golden emulator |
| Differential fuzz (E15) | `dune exec ./test/fuzz/fuzz_test.exe` | random programs: RTL == emulator |
| ISA manual == single ISA (D2) | `dune exec ./test/isaref/isaref_test.exe` | generated manual == one definition |
| z3: atomic multi-pin write (A2) | `python3 formal/atomic_multipin_z3.py` | proof |
| z3: wrap-safe fire rule (A1) | `python3 formal/wrap_safe_time_z3.py` | proof |
| z3: backpressure no-loss (A5) | `python3 formal/backpressure_z3.py` | proof |
| z3: PIFO min-select (E2) | `python3 formal/minsel_z3.py` | proof |
| E12: sigrok UART+SPI oracle | `bash test/sigrok/run_sigrok.sh` | third-party decoder |
| E12: sigrok I2C oracle | `bash test/sigrok/run_sigrok_i2c.sh` | third-party decoder |

The sigrok rows are **best-effort** (skipped-not-failed if `sigrok-cli` is
absent, mirroring CI); everything else is required. Exit code is `0` iff every
required artifact passed.

**Measured locally** (the author's machine, macOS/arm64, versions below):
`11 PASS, 0 FAIL, 0 SKIP` in **≈17 s** wall-clock. A clean-machine outsider's
time is the remaining external step (see *Honest scope* below).

---

## Pinned environment 1 — Docker (self-contained, core suite)

```bash
docker build -t pe-chip .      # ~first build pulls the opam base + compiles deps
docker run --rm pe-chip        # runs ./reproduce.sh (core suite + timing)
```

The `Dockerfile` pins the OCaml base image (`ocaml/opam:debian-12-ocaml-5.3`),
the opam deps, and the Python stack (z3, cocotb, pytest). It deliberately does
**not** bundle the RTL→GDS flow (see below).

> **Honest status of the Docker build:** the image *definition* and all version
> pins are provided and cross-checked against the actually-installed tools
> (table below). The image build itself was **not executed in the authoring
> environment** (no running Docker daemon there), so a clean-machine build +
> `docker run` time is still an external step. The pins are real, not guessed.

## Pinned environment 2 — Nix (core suite + EDA shell)

```bash
nix develop            # fast-suite shell: OCaml 5.3 + dune + z3 + sigrok-cli
./reproduce.sh

nix develop .#eda      # additionally wires the exact nix-store EDA tool paths
                       # pinned in local-flow/.toolpaths (LibreLane/OpenROAD/…)
```

`flake.nix` pins `nixpkgs` to `nixos-24.11` for the fast toolchain. The EDA
tools are referenced by their realised nix-store paths (from
`local-flow/.toolpaths`) rather than rebuilt, because those are the precise
derivations LibreLane expects.

---

## Pinned tool versions

Every version below was **read off the environment that produced this repo's
evidence** (OCaml via the committed `_opam` switch; EDA via the realised
nix-store paths in `local-flow/.toolpaths`), not invented.

### Core suite (in the Docker image / `nix develop`)

| Tool | Pinned version | How verified |
|---|---|---|
| OCaml compiler | 5.3.0 | `ocaml --version` (opam switch `ocaml-base-compiler.5.3.0`) |
| dune | 3.24.2 | `dune --version` |
| hardcaml | v0.17.1 | `opam list` (+ `ppx_hardcaml` v0.17.1) |
| hardcaml_waveterm | v0.17.0 | `opam list` |
| js_of_ocaml(-compiler/-ppx) | 6.4.1 | `opam list` |
| ppx_jane | v0.17.0 | `opam list` |
| zarith | 1.14 | `opam list` |
| z3 (python module) | 5.3.3 | `python3 -c "import z3; print(z3.get_version_string())"` → pip `z3-solver==5.3.3.0` |
| cocotb | 2.1.0 | `python3 -c "import cocotb; print(cocotb.__version__)"` |
| cocotbext-{uart,spi,i2c} | 0.1.4 / 0.5.0 / 0.1.2 | pinned in `Dockerfile` (used by `test/cocotbext`) |
| pytest | 8.4.2 | pinned in `Dockerfile` |
| sigrok-cli | 0.7.2 | `test/sigrok/run_sigrok.sh` output (+ libsigrokdecode 0.5.3) |

> Note: the OCaml CI matrix also builds on 5.1 (see `pe_chip.opam`,
> `ocaml {>= "5.1"}`); 5.3.0 is the canonical/pinned switch.

### Heavy RTL→GDS layer (nix-store pins, `local-flow/.toolpaths` / `nix develop .#eda`)

| Tool | Pinned version | Source |
|---|---|---|
| LibreLane | 3.0.4 | nix-store path in `local-flow/.toolpaths` |
| OpenROAD | 2026-02-17 | nix-store path |
| Yosys (with plugins) | 0.62 | nix-store path |
| Magic | 8.3.623 | nix-store path |
| KLayout | 0.30.7 | nix-store path |
| Netgen | 1.5.316 | nix-store path |
| Verilator | 5.044 | nix-store path |
| Icarus iverilog (EDA flow) | s20250103-60 | nix-store path |
| PDK | IHP sg13g2 / CMOS5L | `local-flow/install-pdk.sh`, `PDK=ihp-sg13cmos5l` |

> The author's interactive macOS host additionally has Homebrew `iverilog 13.0`
> and `yosys 0.69+post` on PATH; those are **not** the pinned EDA-flow versions.
> The authoritative RTL→GDS versions are the nix-store ones above, which
> `source local-flow/env.sh` and `nix develop .#eda` put on PATH.

---

## The heavy layer: RTL → GDS

This is deliberately **not** in the Docker image: a full LibreLane + IHP PDK +
OpenROAD stack is large and PDK-coupled, and a Docker layer cannot honestly
reproduce the exact nix-store derivations LibreLane expects. It is pinned and
reproduced through nix instead:

```bash
source local-flow/env.sh                 # or: nix develop .#eda
# full verification dashboard + the symbolic reset proof:
bash tools/dashboard/gen_dashboard.sh
bash formal/reset_proof.sh
# the layout (RTL -> GDS):
python tt/tt_tool.py --harden --ihp --no-docker
# equivalently, the raw LibreLane invocation (paper, sec:repro):
python -m librelane --pdk ihp-sg13cmos5l --manual-pdk \
       --pdk-root "$PDK_ROOT" src/config_merged.json
```

The paper's *Reproducing everything* section (`paper/pe_chip.tex`,
`\label{sec:repro}`) additionally lists the iverilog RTL testbenches
(`rtl/pe_soc_a3_tb.v`, `rtl/pe_soc_mt_tb.v`, …) and the Verilated host driver
(`bash host/run_host.sh`). These need `iverilog` / `verilator` and are part of
the EDA shell, not the EDA-free Docker image.

---

## Honest scope

- **Provided and done:** a pinned Docker image definition, a pinned Nix flake,
  and a single one-command entrypoint (`./reproduce.sh`) that runs the full core
  suite green and reports the wall-clock time. All version pins are real and
  cross-checked against the installed toolchain (table above).
- **Verified here:** the core suite runs green via `./reproduce.sh`
  (`11 PASS, 0 FAIL, 0 SKIP`, ≈17 s) in the author's environment. The version
  pins were read from that environment.
- **Remaining external step:** an **outsider on a clean machine** building the
  pinned image/flake and running the suite + GDS end-to-end, and reporting their
  time. The Docker image build was not executed in the authoring environment
  (no Docker daemon), and the clean-room outsider run is by definition external.
  That is the one gap keeping I2 at 🟡.
