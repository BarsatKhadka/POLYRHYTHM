# POLYRHYTHM

**A timing-certified programmable I/O architecture for concurrent protocol emulation.**
Entry for the Jane Street *"Can you design a chip?"* / Tiny Tapeout challenge.

> Built in Hardcaml (OCaml) + Verilog, hardened through the real Tiny Tapeout IHP
> 130 nm CMOS5L flow. The git repo is named `PE-Chip` for historical reasons; the
> project's name is **POLYRHYTHM**.

A protocol is just a sequence of **timed I/O events** — *set this pin, to this value,
at this time*. POLYRHYTHM makes that the hardware abstraction: a small instruction set
computes events, a priority queue orders them by deadline, and a free-running time
counter fires them. Instruction execution is decoupled from signal timing, so the same
silicon emulates **any** serial or timed protocol by loading new firmware — and runs
**four of them at once**, each on its own pins, with **zero cross-thread timing jitter**
on scheduled outputs.

![POLYRHYTHM architecture](docs/img/polyrhythm_architecture.png)

## Highlights

- **Four concurrent contexts.** A shared sequencer round-robins instruction issue across
  four execution contexts; event *dispatch* is independent per context, so two protocols
  firing on the same clock tick never delay each other (formally-verified zero
  cross-thread output-fire jitter for schedulable events).
- **Transmit and receive.** Timed sampling (`SAMPLE`), edge timestamping (`TSTAMP`), a
  16-entry RX FIFO per context, and reactive control (`WAITPIN`/`BRPIN`) — four protocols
  can be received concurrently and isolated. An on-chip CRC verb computes checksums off
  the fire path.
- **SRAM-backed wide firmware.** Context 0 uses a 256×32 IHP SRAM macro (holds a full USB
  low-speed packet); contexts 1–3 use 32-word register files.
- **Signed off, not just simulated.** IHP 130 nm CMOS5L, 6×4 Tiny Tapeout tile, 50 MHz
  closed at all three PVT corners; DRC/LVS clean; **official Tiny Tapeout precheck passes**;
  RTL ≡ routed-netlist proven by sequential equivalence.

## Verified results

| What | Result |
|---|---|
| Process / tile | IHP 130 nm CMOS5L, 6×4 Tiny Tapeout |
| Clock | 50 MHz (20 ns), closed at **slow / typ / fast = +3.34 / +8.87 / +11.32 ns** setup |
| Hold | positive all corners (+0.64 / +0.31 / +0.11 ns) |
| Area / utilization | 898,916 µm² cell area, ~78% |
| Physical signoff | 0 max-slew, 0 max-cap, DRC clean, LVS match, **TT precheck ✅** |
| Protocol breadth | 41 implementations of 39 distinct protocols, 6 signalling families |
| Encoder↔decoder | 69,136 exhaustive inverse tests ✅ |
| RTL ↔ emulator | 16,000 differential tests ✅ |
| Gate-level | RTL + routed-netlist cocotb test ✅; 14-family netlist decode campaign |
| Formal | Z3 isolation/scheduler proofs; RTL SMT checks; **RTL ≡ routed-netlist equivalence (ABC)** |

All of the above is exercised by the real GitHub CI (`gds` harden, `precheck`,
`gl_test`, `timing_signoff`). Fabricated-silicon measurement remains future work.

## Instruction set

`LOAD` · `SET` · `SHIFT` · `SETC` · `BRNZ` · `BRPIN` · `WAITPIN` · `SETM`
(multi-pin / `SAMPLE` / `TSTAMP`) · `CRC`. A single-source ISA definition drives the
assembler, disassembler, and hardware decoder, so emitter and decoder are a
provably-inverse pair.

## Pin map

Top module `tt_um_barsat_pe_chip_mt_hs_rx_bm`.

| Pins | Function |
|---|---|
| `ui[0]` `host_sck`, `ui[1]` `host_mosi`, `ui[2]` `host_cs_n`, `ui[3]` `run` | SPI firmware loader + load/run mode select |
| `uo[0..7]`, `uio[0..7]` | Emulated-protocol I/O (pins 0–15), partitioned across the four contexts by disjoint ownership masks |

**Operation:** hold `rst_n` low to reset (with `host_cs_n` high); with `run=0`, clock
32-bit instruction words MSB-first into `host_mosi` on the rising edge of `host_sck`;
raise `host_cs_n`, then set `run=1`. The sequencer executes the loaded firmware and
drives the protocol waveform on the output pins.

## Reproduce

```sh
# Gate-level / RTL functional test (cocotb + iverilog) — the TT test harness
cd test
make                 # RTL simulation: load UART-0x55 firmware, run, decode -> PASS
make GATES=yes       # gate-level simulation against the routed netlist

# OCaml/Hardcaml model + ISA + differential + oracle suites
opam switch create . --deps-only   # recreate the toolchain (the _opam dir is gitignored)
dune build @runtest

# Physical build is the standard Tiny Tapeout flow (no local PDK needed):
#   the .github/workflows/gds.yaml action hardens on IHP CMOS5L and runs precheck.
```

## Repository layout

| Path | Contents |
|---|---|
| `src/` | Submitted Verilog: SoC top (`pe_soc_mt_hs_rx_bigmem.v`), sequencer, head-sort PIFO, program memories, SRAM blackbox; `config.json` / `user_config.json` (LibreLane) |
| `macros/sram256/` | Vendored, unmodified IHP 256×32 SRAM macro (GDS/LEF/LIB) |
| `lib/`, `rtl/` | Hardcaml sources: single-source ISA, emulator, DSL, sequencer; generated RTL + testbenches |
| `test/` | cocotb TT harness + the 41-protocol suite (independent decoders, oracles, loopback) |
| `formal/` | Z3 proofs, yosys/ABC equivalence, SMT-BMC, mutation sweeps |
| `eval/` | Baselines and queue-organization ablations |
| `docs/` | [`info.md`](docs/info.md) (TT datasheet), architecture, verification, metrics |
| `paper/` | [`pe_chip.tex`](paper/pe_chip.tex) / `pe_chip.pdf` — the write-up |
| `.github/workflows/` | `gds` (harden + precheck + timing signoff + gate-level test), `test`, `docs` |

## Documentation

- **Write-up:** [`paper/pe_chip.pdf`](paper/pe_chip.pdf) — architecture, verification, evaluation.
- **Datasheet:** [`docs/info.md`](docs/info.md) — the Tiny Tapeout project-page datasheet.
- **Architecture:** [`docs/architecture.md`](docs/architecture.md) · **ISA:** [`docs/isa_reference.md`](docs/isa_reference.md)
- **Verification & timing:** [`docs/evidence.md`](docs/evidence.md) · [`docs/timing_gate.md`](docs/timing_gate.md)
