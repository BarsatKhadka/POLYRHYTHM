<div align="center">

# POLYRHYTHM

### A programmable I/O chip for concurrent protocol emulation

Emulates serial and timed protocols in firmware — UART, SPI, I²C, USB, 1-Wire, and more — four at a time.

[![GDS · precheck](https://github.com/BarsatKhadka/POLYRHYTHM/actions/workflows/gds.yaml/badge.svg?branch=main)](https://github.com/BarsatKhadka/POLYRHYTHM/actions/workflows/gds.yaml)
![Tiny Tapeout](https://img.shields.io/badge/Tiny%20Tapeout-IHP%20sg13%20CMOS5L-5e35b1)
![Process](https://img.shields.io/badge/process-130%20nm-blue)
![Tile](https://img.shields.io/badge/tile-6×4-informational)
![Clock](https://img.shields.io/badge/clock-50%20MHz%20·%20all%20corners-success)
![HDL](https://img.shields.io/badge/HDL-Hardcaml%20%2B%20Verilog-orange)
![License](https://img.shields.io/badge/license-Apache--2.0-green)
[![DOI](https://zenodo.org/badge/DOI/10.5281/zenodo.25618406.svg)](https://doi.org/10.5281/zenodo.25618406)

**[Paper](https://barsat.dev/POLYRHYTHM-paper.pdf)** · **[DOI](https://doi.org/10.5281/zenodo.25618406)** · **[Datasheet](docs/DATASHEET.pdf)** · **[Architecture](docs/architecture.pdf)** · **[ISA](docs/isa_reference.md)** · **[Challenge](challenge-instructions.md)**

<br/>

<img src="docs/img/polyrhythm_architecture.png" width="92%" alt="POLYRHYTHM architecture"/>

</div>

<br/>

A protocol is really just a list of *timed events*: "put this pin at this value, at this
time." Instead of hard-wiring a block for UART, another for SPI, another for I²C,
POLYRHYTHM computes those events in software and plays them back with exact timing in
hardware. Load a short program and the same silicon becomes whatever protocol you
need — UART, SPI, I²C, USB, 1-Wire, Manchester, DShot, servo PWM, and more — and it
runs **four of them concurrently**, each on its own pins.

Built in Hardcaml + Verilog and hardened through the real Tiny Tapeout IHP 130 nm flow,
for the Jane Street *"Can you design a chip?"* challenge. *(The repo is named `PE-Chip`
for historical reasons; the project is **POLYRHYTHM**.)*

## How it works

A tiny instruction set builds events, a priority queue keeps them sorted by deadline, and
a free-running counter fires each one the moment its time arrives. Because *computing* an
event is separate from *firing* it, four programs share one sequencer yet never steal each
other's timing — when two outputs are due on the same clock tick, both fire on that tick
(formally-verified zero cross-thread jitter for schedulable events).

The chip also listens: it samples pins at scheduled times, timestamps incoming edges,
buffers received data per context, and reacts to live inputs (`WAITPIN`/`BRPIN`). One
context is backed by a 256-word SRAM to hold a wide program (a full USB low-speed packet);
the other three use small register files. The instruction set —
`LOAD · SET · SHIFT · SETC · BRNZ · BRPIN · WAITPIN · SETM · CRC` — comes from a single
source definition shared by the assembler, disassembler, and hardware decoder, so emitter
and decoder are a provably-inverse pair.

## What's verified

| | |
|---|---|
| **Timing** | 50 MHz closed at all three PVT corners — setup slack +3.34 / +8.87 / +11.32 ns (slow/typ/fast), hold positive everywhere |
| **Physical** | 0 slew/cap violations, DRC clean, LVS match, **official Tiny Tapeout precheck passes** · 898,916 µm² in a 6×4 tile (~78%) |
| **Breadth** | 41 protocol implementations, 39 distinct, across 6 signalling families |
| **Correctness** | 69,136 exhaustive encoder↔decoder tests · 16,000 RTL-vs-model differential tests · checked by *independent* decoders |
| **Formal** | Z3 isolation/scheduler proofs · RTL SMT checks · **RTL ≡ routed-netlist equivalence (ABC)** |
| **Gate level** | cocotb functional test on the routed netlist · 14-family netlist decode campaign |

Everything above runs in the real GitHub CI (harden → precheck → gate-level test →
timing signoff). Not yet fabricated — results are from simulation, formal verification,
and the physical signoff flow.

## Reproduce

The functional test loads a UART program over SPI, runs the chip, and decodes the output
with an independent receiver:

```sh
cd test
make              # RTL simulation      → receives 0x55, PASS
make GATES=yes    # same test on the routed gate-level netlist
```

Rebuilding the chip needs nothing installed locally — the Tiny Tapeout GitHub Action
(`.github/workflows/gds.yaml`) hardens it on IHP CMOS5L and runs the precheck. For the
Hardcaml model and ISA suites:

```sh
opam switch create . --deps-only
dune build @runtest
```

## Pins

Top module `tt_um_barsat_pe_chip_mt_hs_rx_bm`.

| Pins | Function |
|---|---|
| `ui[0..3]` | `host_sck`, `host_mosi`, `host_cs_n`, `run` — SPI firmware loader + load/run mode |
| `uo[0..7]`, `uio[0..7]` | Emulated-protocol I/O, split across the four contexts by disjoint pin ownership |

Reset with `rst_n` low; load firmware with `run=0` (clock 32-bit words MSB-first on
`host_sck`); set `run=1` and the chip plays the protocol.

## Layout

| Path | Contents |
|---|---|
| `src/` | Submitted Verilog (SoC top, sequencer, head-sort queue, memories) + LibreLane config |
| `macros/sram256/` | Unmodified IHP 256×32 SRAM macro |
| `lib/`, `rtl/` | Hardcaml sources (single-source ISA, emulator, DSL, sequencer) + testbenches |
| `test/` | cocotb harness and the 41-protocol suite |
| `formal/` | Z3 proofs, equivalence checks, mutation sweeps |
| `eval/` | Baselines and queue-design ablations |
| `docs/` | [`info.md`](docs/info.md) datasheet, architecture, verification, metrics |
| `paper/` | The whitepaper ([`pe_chip.pdf`](paper/pe_chip.pdf) / [`.tex`](paper/pe_chip.tex)) |

---

<div align="center">
Read the <a href="https://barsat.dev/POLYRHYTHM-paper.pdf">paper</a> for the architecture, concurrency guarantees, and full verification story — or the <a href="docs/DATASHEET.pdf">datasheet</a> for pin, timing, and register detail.
</div>
