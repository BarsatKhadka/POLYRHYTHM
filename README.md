# POLYRHYTHM

A small chip that can speak almost any serial protocol — UART, SPI, I²C, USB, 1-Wire,
Manchester, DShot, servo PWM, and more — without a dedicated block for each one. You
load a short program, and the same silicon becomes whatever protocol you need. It can
run **four of them at the same time**, each on its own pins.

Built in Hardcaml + Verilog and hardened through the real Tiny Tapeout IHP 130 nm flow,
for the Jane Street *"Can you design a chip?"* challenge. (The repo is named `PE-Chip`
for historical reasons; the project is **POLYRHYTHM**.)

## The idea

A protocol is really just a list of *timed events*: "put this pin at this value, at this
time." So instead of hard-wiring each protocol, POLYRHYTHM computes those events in
software and plays them back with exact timing in hardware.

A tiny instruction set builds the events, a priority queue keeps them sorted by deadline,
and a free-running counter fires each one the moment its time arrives. Because *computing*
an event is separate from *firing* it, four programs can share one sequencer yet never
steal each other's timing — when two outputs are due on the same clock tick, both fire on
that tick.

![POLYRHYTHM architecture](docs/img/polyrhythm_architecture.png)

The chip also listens: it can sample pins at scheduled times, timestamp incoming edges,
buffer received data per context, and react to live inputs (`WAITPIN`/`BRPIN`). One
context is backed by a 256-word SRAM so it can hold a wide program (a full USB low-speed
packet); the other three use small register files.

## What's verified

- **50 MHz, closed at all three PVT corners** (slow/typ/fast setup slack +3.34 / +8.87 / +11.32 ns), hold positive everywhere.
- **Clean physical signoff:** 0 slew/cap violations, DRC clean, LVS match, and the **official Tiny Tapeout precheck passes**. 898,916 µm² in a 6×4 tile (~78% full).
- **41 protocol implementations** (39 distinct, 6 families), checked against independent decoders — not our own.
- **Heavy correctness testing:** 69,136 exhaustive encoder↔decoder tests, 16,000 RTL-vs-model differential tests, gate-level simulation, and formal proofs — including machine-checked equivalence between the RTL and the final routed netlist.

Everything above runs in the real GitHub CI (harden → precheck → gate-level test →
timing signoff). It hasn't been fabricated yet — results are from simulation, formal
verification, and the physical signoff flow.

## Try it

The functional test loads a UART program over SPI, runs the chip, and decodes the output
with an independent receiver:

```sh
cd test
make              # RTL simulation  -> receives 0x55, PASS
make GATES=yes    # same test on the routed gate-level netlist
```

To rebuild the chip yourself, there's nothing special to install locally — the Tiny
Tapeout GitHub Action (`.github/workflows/gds.yaml`) hardens it on IHP CMOS5L and runs
the precheck. For the Hardcaml model and ISA suites:

```sh
opam switch create . --deps-only
dune build @runtest
```

## Pins

Top module `tt_um_barsat_pe_chip_mt_hs_rx_bm`.

- `ui[0..3]` — `host_sck`, `host_mosi`, `host_cs_n`, `run` (SPI loader + mode select)
- `uo[0..7]`, `uio[0..7]` — the emulated-protocol I/O, split across the four contexts by disjoint pin ownership

Reset with `rst_n` low; load firmware with `run=0` (clock 32-bit words MSB-first on
`host_sck`); then set `run=1` and the chip plays the protocol.

## Where things live

- `src/` — the submitted Verilog (SoC top, sequencer, head-sort queue, memories) + LibreLane config
- `macros/sram256/` — the unmodified IHP 256×32 SRAM macro
- `lib/`, `rtl/` — Hardcaml sources (single-source ISA, emulator, DSL, sequencer) and testbenches
- `test/` — the cocotb harness and the 41-protocol suite
- `formal/` — Z3 proofs, equivalence checks, mutation sweeps
- `eval/` — baselines and the queue-design ablations
- `docs/` — [`info.md`](docs/info.md) (datasheet), architecture, verification, metrics
- `paper/` — the full write-up ([`pe_chip.pdf`](paper/pe_chip.pdf) / [`.tex`](paper/pe_chip.tex))

## Read more

The [paper](paper/pe_chip.pdf) covers the architecture, the concurrency guarantees, and
the full verification story. [`docs/info.md`](docs/info.md) is the Tiny Tapeout datasheet.
