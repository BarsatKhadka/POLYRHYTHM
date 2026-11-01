# PE-Chip Roadmap

Protocol-emulator ASIC for the Jane Street / Tiny Tapeout challenge.
A tiny CPU with an instruction set built for reading pins, writing pins, and hitting timing exactly.

- **Deadline:** 18 Jan 2027
- **Process:** IHP 130nm CMOS5L via Tiny Tapeout, **6x4 tiles** (rules changed from 8x4)
- **HDL:** Hardcaml (OCaml)
- **Setup:** solo, simulation only

---

## Re-plan — 31 Oct 2026 (supersedes the phase detail below where they conflict)

After a scouting pass over the ~25-entrant field (see memory `competitive-landscape`,
`pe-chip-differentiation-plan`) and a deep-novelty pass, the strategy is committed:

- **Flexibility is the #1 axis, proven by method.** "Can it be reprogrammed for protocols it
  wasn't designed for?" is the whole point (the "it's like an FPGA" goal). Breadth of *reachable*
  protocols is central and NOT traded against verification — method is how we prove the
  flexibility is real. The verification pyramid in **[`docs/methodology.md`](docs/methodology.md)**
  (~9.5 of ~11 wks) *is* the build plan. **Layer 0 is a protocol factory** (one ISA record →
  assembler+emulator), so each protocol is cheap firmware + a test. Demonstrate a
  capability-spanning library — UART/SPI/I2C (core, airtight) · JTAG/SWD/PS-2/1-Wire/WS2812
  (nearly free) · USB-LS (transform socket) · CAN (arbitration) — plus **hash-sealed held-out
  protocols** as the flexibility proof. We don't out-firmware Chanclon's 47 by hand; we out-*reach*
  the field and prove it.
- **6x4 is the budget, committed.** The organizer steered entrants to 6x4 and left 8x4
  unconfirmed. The Phase 1 "architect for 8x4" guidance below is **retired** -- design to 6x4.
  Our budget already fits (~45%, S10a of architecture.md).
- **The queue is a PIFO** (rank = absolute fire-time), plain FIFO as the proven fallback. The
  one property -- *queue never empty at a due appointment* -- is the DAE no-loss-of-decoupling
  invariant, the PIFO occupancy invariant, and the **no-underrun theorem** (methodology Layer 2),
  all at once. Architecture frozen; see `docs/architecture.md`.
- **Mandatory build item:** pipeline the SRAM fetch (issue PC+1 while decoding) -- the IHP macro
  has a 1-cycle registered output, so an unpipelined fetch silently halves every throughput
  margin. Re-verify the measured ~96 MHz path includes SRAM access from PC.
- **cake_lpr** re-checks our SAT UNSATs from day one (don't cede Chanclon's crown jewel; plugs
  `hardcaml_verify` issue #1). Decide the integration before writing the first `Sec` call.

**Revised phase mapping (Phases 3-8 below are reorganized by the pyramid):** Phase 3 = the ISA
record (methodology Layer 0, the keystone) + generated assembler/disassembler. Phase 4 = emulator
+ external oracle (Layer 5) + metamorphic props (Layer 6). Phase 5 = RTL (PIFO queue, pipelined
fetch) + decoder equivalence (Layer 1) + lockstep co-sim (Layer 4). Phase 6 = the no-underrun
theorem (Layer 2) + netlist equivalence (Layer 3). Phase 7 = harden at 6x4. Phase 8 = sealed
held-out protocols + writeup + submit.

---

## Scope

- **In:** UART, SPI, I2C + timestamped edge queue + CRC/encoding layer
- **Demo:** one extra protocol (JTAG or PS/2) added in firmware only, architecture frozen
- **Cut:** 10Mbit Ethernet
- **Maybe:** low-speed USB, only if ahead of schedule

## Constraints

- **Pins:** 8 input-only, 8 output-only, 8 bidirectional. Only the 8 bidirectional ones can do
  open-drain and turnaround, so those are the protocol port. The rest carry host interface and debug.
- **Area:** **6x4 = 1289.28 x 710.64 um = 916,214 um2** is the current maximum. The rules
  previously said 8x4 and now say 6x4, with 8x4 (~30% more) "under consideration" --
  design for 6x4, treat 8x4 as upside. Placement targets 60%
  density, so **usable cell area is ~550,000 um2**. Flops are expensive, so instruction memory needs an SRAM macro.
- **Clock:** one clock, up to ~64MHz from the board; template default is 50 MHz (20 ns).
  Max frequency = timing resolution, since one cycle is the finest expressible time step.
- **Bidirectional pins:** three 8-bit buses -- `uio_in` (read), `uio_out` (drive),
  `uio_oe` (per-bit direction, 1=drive). Open-drain I2C = hold `uio_out`=0 and toggle
  `uio_oe`. `rst_n` is active-low, so invert it for Hardcaml's active-high `~clear`.

---

## Phase 0 — Foundations (1 week)

- [x] Read the Tiny Tapeout docs once
- [x] Install opam, OCaml, dune
- [x] Install Hardcaml, build a counter, view the waveform with `Hardcaml_waveterm`
- [x] Emit Verilog from it with `Rtl.print`

**Done when:** a Hardcaml counter simulates, and its Verilog compiles under `iverilog`. ✅

Toolchain: OCaml 5.3.0 in a local opam switch (`_opam/`), Hardcaml v0.17.1, dune 3.24.2.
Hardcaml v0.17.1 requires OCaml >= 5.3.0. `zarith` needs the brew packages `pkgconf` and `zlib`.

    dune exec ./phase0/counter.exe                 # simulate, print waveform
    dune exec ./phase0/counter.exe -- --verilog    # emit Verilog

## Phase 1 — Close the flow loop (1 week)

**Template:** `github.com/TinyTapeout/ttihp-verilog-template` branch **`cmos5l`**
(not a separate repo -- a branch on the IHP template). Uses `pdk: ihp-sg13cmos5l` and
`TinyTapeout/tt-gds-action@ihp-cmos5l`. PDK support files live in `tt-support-tools`
branch `ihp-sg13cmos5l` under `tech/ihp-sg13cmos5l/`.

CI jobs: `gds` (RTL->GDS + reports) -> `precheck` (submission rules) -> `gl_test`
(re-runs the testbench on the *synthesised netlist*) -> `viewer` (browsable layout on
GitHub Pages). Defaults: `CLOCK_PERIOD: 20` ns = 50 MHz, `PL_TARGET_DENSITY_PCT: 60`.

**[RESOLVED 31 Oct 2026: 6x4 is the committed budget -- the organizer steered entrants to 6x4
and 8x4 is unconfirmed. The analysis below is kept as history; ignore its "architect for 8x4"
conclusion.]**

**Open issue -- 8x4 is not available on CMOS5L yet.** The challenge mandates 8x4, but
`tech/ihp-sg13cmos5l/` has def blocks only up to `8x2`, and its `tile_sizes.yaml` has no
`8x4` entry. The sg13g2 PDK *does* have `tt_block_8x4_pgvdd.def`, so this looks unfinished
rather than deliberate (cmos5l support-tools last touched 2026-03-29). Largest four-row
block on CMOS5L today is **6x4 = 1289.28 x 710.64 um ~ 0.92 mm2**, vs 8x4's
**1724.16 x 710.64 um ~ 1.23 mm2** -- a 25% difference.
Writing `tiles: "8x4"` anyway does not work: `project_info.py` validates it against the
`tile_sizes.yaml` keys and rejects it ("Invalid value for 'tiles'"). Adding it needs two
files -- a one-line `tile_sizes.yaml` entry (`8x4: "0 0 1724.16 710.64"`, matching sg13g2)
plus `def/tt_block_8x4_pgvdd.def`, the floorplan/PDN template. The def cannot be copied from
sg13g2 because the power grid pitch differs (`FP_PDN_VPITCH` 38.87 vs 50.0). And since
`tt-support-tools` is a pinned submodule, a local patch would only work in our own fork --
official submissions are hardened with TT's copy, so the fix has to land upstream.
**How to handle it.** 8x4 is the sanctioned budget -- the rules mandate it twice -- and the
rules say "*planned* maximum", so the plan precedes the tooling. TT must add the CMOS5L 8x4
def block for this shuttle to run at all, and the template Jane Street sends via the sign-up
form may already include it.
-> **Architect for 8x4 / 1.23 mm2.** Do not shrink the design to 0.92; area decides how much
   of the ISA and how many novel blocks survive.
-> **Harden at 6x4 while learning the flow.** Phase 1 works identically at 6x4; `tiles:` is a
   one-character change once 8x4 lands.
-> **Keep Phase 6 blocks modular as the fallback.** If 8x4 never arrives, drop the capture
   FIFO and encoding layer to fit 6x4 -- the core does not get redesigned.
-> **Checkpoint: if 8x4 is unavailable at the end of Phase 2 (~3 weeks), re-plan the area
   budget then**, while it is still cheap. That is also when the SRAM answer lands.
-> Ask asic-competition@janestreet.com whether 8x4 will be added; consider an issue on
   TinyTapeout/tt-support-tools.

- [ ] Fill in the Jane Street sign-up form (gates the official template + submission link)
- [x] Get the `cmos5l` template + PDK working (done locally -- see `local-flow/README.md`)
- [x] Confirm the flow produces a GDS (**run locally, not in CI** -- minutes, no push needed)
- [x] Read the area and timing reports, write the numbers down (below)
- [x] Build a UART transmitter and harden it (`uart/uart_tx.ml`)
- [ ] Optional: push once to get a CI run as a second opinion

**Done when:** your own UART TX has a GDS and you know your real cell budget as a number. DONE

### Measured results -- UART TX @ 115200 baud, 1x1 tile, ihp-sg13cmos5l

Sign-off clean at all three PVT corners (typ 1.20V/25C, slow 1.08V/125C, fast 1.32V/-40C):
setup, hold, slew, cap, fanout, power-grid, antenna, magic DRC, routing DRC and LVS all **0**.

| metric | value |
|---|---|
| worst setup slack | **+13.74 ns** of a 20 ns period (logic path ~6.3 ns -> closes near ~160 MHz) |
| worst hold slack | +0.167 ns (47 delay cells inserted automatically) |
| standard cell area | **3,368 um2** |
| standard cells | 235 |
| flip-flops | 24 (9-bit baud counter + 8-bit shifter + 3-bit tally + 2-bit state) |
| utilisation | 11.6% of a 1x1 tile |

**Area anchor.** One UART transmitter = 3,368 um2. At the 60% placement density the flow targets:

| tiles | die area | usable cell area | = UART TXs |
|---|---|---|---|
| 1x1 | 31,318 um2 | 18,791 um2 | 6 |
| **6x4 (current max)** | **916,214 um2** | **549,728 um2** | **163** |
| 8x4 (possible upside) | 1,225,257 um2 | 735,154 um2 | 218 |

So a complete fixed-function protocol block costs ~0.5% of the budget. **Protocols are cheap;
the programmable machinery and the instruction memory are what will actually cost.** That is
the number Phase 2 (SRAM) and Phase 3 (ISA) should be budgeted against.

For comparison, the earlier 8-bit counter was 1,147 um2 / 53 cells / 8 flops.

## Phase 2 — De-risk instruction memory (DONE)

**2 KB of real SRAM, placed, routed and LVS-clean in an 8x4 tile.**
Full recipe: **[`docs/sram-solution.md`](docs/sram-solution.md)**.

- [x] Confirm the CMOS5L PDK ships SRAM (30 macros, Apache 2.0, from IHP)
- [x] Establish the density numbers
- [x] Get the flow to place and route one
- [x] Get it DRC/LVS clean
- [x] Obtain an 8x4 CMOS5L tile template

### Result -- `RM_IHPSG13_1P_512x32_c2_bm_bist` on an 8x4 tile

    all 74 stages, GDS produced (5.8 MB)
    LVS errors                     0
    LVS unmatched pins / nets      0
    critical disconnected pins     0
    KLayout DRC errors             0
    routing DRC errors             0
    antenna violations             0
    setup / hold violations        0
    power grid violations          0
    (24 Magic illegal-overlap warnings, waived -- see the doc)

    die area           1,225,260 um2   (8x4)
    worst setup slack       +8.67 ns   of 20 ns
    worst hold slack        +0.13 ns

**The macro is in the final netlist**, wired to the clock tree:

    RM_IHPSG13_1P_512x32_c2_bm_bist \sram_test_i.sram_i (.A_CLK(clknet_1_0__leaf_clk), ...)

### Budget

| | um2/bit | 512 x 32 bits (2 KB) | % of 6x4 usable |
|---|---|---|---|
| flip-flops | 49.0 (measured) | 802,816 um2 | 146% -- does not fit |
| `1P_512x32` SRAM | ~4.9 | 79,720 um2 | **14.5%** |

**2 KB of program memory for ~15% of the budget** (10.8% if 8x4 arrives). PIO gets 32 instructions shared across
four state machines. **Phase 3 can assume real memory.**

### How it was unblocked

LibreLane gates macro power *logical* connection and pdngen's macro *grid* on the same
flag, and on a TT tile they conflict: on -> empty grid, PDN-0233 at stage 21; off -> pins
float. pdngen also deliberately trims stripes around macros, so no placement can help
(verified: 12 positions, identical failure).

Fix is to split the two jobs across two plugin steps:
- `Project.ExtendPowerStripes` (from the prism entry, Apache 2.0) draws the physical stripes
- `Project.ConnectMacroPower` (`odb_connect_macro_power.py`, ours) makes the logical hookup

Also required: the 8x4 tile template from
`git clone -b cmos-8x4 https://github.com/kdp1965/tt-support-tools tt`.

## Phase 3 — Design the ISA (2 weeks)

**To get architecture proposals** (from another model, a teammate, anyone): hand them
[`docs/architecture-brief.md`](docs/architecture-brief.md). It is self-contained -- goal,
verified constraints, measured costs, what the protocols demand, the PIO teardown, the
standalone asymmetry, novelty candidates, open questions, and what a good answer looks like.

**The design lives in [`docs/architecture.md`](docs/architecture.md)** -- core idea, block
diagram, the seven verbs, 32-bit encoding, the sync rule, registers, pin budget and open
questions. Validated against a full I2C transaction in
[`docs/i2c-test.md`](docs/i2c-test.md).

Two living documents drive this phase:
- **[`docs/capability-checklist.md`](docs/capability-checklist.md)** -- the acceptance test.
  Every row is something a protocol demands; the ISA is done when every row a target
  protocol needs has an answer. Filled in from evidence, not imagination.
- **[`docs/design-notes.md`](docs/design-notes.md)** -- the research behind it. Not a blank page: It holds the
cycles-per-bit table, the protocol->feature ladder covering every protocol the challenge names,
the PIO teardown (what to steal, where the walls are, and why being standalone changes
everything), the novelty candidates, and the open questions below.

- [ ] Write one page each on what UART, SPI and I2C need: pin ops, timing precision, bit order, turnaround
- [ ] Draft the instruction set from those pages. Keep control flow constant-time
- [ ] Define the encoding once as an OCaml record
- [ ] Generate the assembler and disassembler from it

**Done when:** text goes in, machine code comes out, and adding an instruction means editing one record.

## Phase 4 — Emulator and firmware, before any RTL (2 weeks)

- [ ] Cycle-accurate ISA emulator in OCaml
- [ ] UART TX firmware, dump the pin waveform to VCD
- [ ] Check the VCD with an outside decoder:
      `sigrok-cli -I vcd:file=out.vcd -P uart:rx=D0:baudrate=115200 -A uart`
- [ ] UART RX, then SPI, then I2C
- [ ] Fix the ISA whenever a protocol is awkward. Expect several rounds

**Done when:** all three protocols run in the emulator and sigrok reads the waveforms as valid.

## Phase 5 — RTL and verification (4 weeks)

- [ ] Datapath in Hardcaml
- [ ] Decoder generated from the Phase 3 record, so RTL and emulator can't drift
- [ ] Co-sim harness: RTL and emulator in one process, compare every pin every cycle
- [ ] `Base_quickcheck` generating random programs
- [ ] `Hardcaml_verify` formal proofs on the edge sequencer, clock divider, bit-stuffer

**Done when:** thousands of random programs agree cycle-for-cycle, and the timing-critical blocks are proven.

## Phase 6 — Novel blocks (3 weeks, trim here if short on time)

- [ ] Timestamped edge queue: core writes `(delta_t, pin_state)`, hardware plays it out
- [ ] Timestamped capture FIFO — a built-in logic analyzer
- [ ] Encoding layer on the shift path: NRZI, bit-stuffing, Manchester, CRC 5/15/16/32
- [ ] Host interface: load programs and stream data over the dedicated pins
- [ ] Per-pin open-drain with glitch-free turnaround

## Phase 7 — Harden for real (2 weeks)

- [ ] Full design through to GDS at 8x4
- [ ] Timing closure, pick the final clock frequency
- [ ] Trim area if over budget, leave room for clock tree and routing

## Phase 8 — Demo and submit (1 week)

- [ ] Add JTAG or PS/2 in firmware only, architecture frozen
- [ ] README, architecture writeup, verification report
- [ ] Submit by 18 Jan 2027

---

## Three rules

1. Phases 1 and 2 come first. They're cheap and they kill the risks that can end the project.
2. Emulator before RTL. Finding out the ISA is wrong should cost a day, not a month.
3. One OCaml definition of the instruction encoding generates the assembler, disassembler, emulator,
   and RTL decoder. That's the core idea of the whole design.

Total is ~16.5 weeks against ~18 available. Almost no slack — Phase 6 is where to cut.
