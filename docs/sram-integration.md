# SRAM macro integration on Tiny Tapeout / IHP CMOS5L

Phase 2 findings. **Sizing was never the hard part — integration is.**

## Sizing: settled

The CMOS5L PDK ships 30 SRAM macros (Apache 2.0, from IHP), at
`$PDK_ROOT/ihp-sg13cmos5l/libs.ref/sg13cmos5l_sram/` with gds, lef, lib (3 corners),
verilog, cdl and per-macro datasheets. Nothing needs to be built or compiled.

Density, measured against this project's own numbers:

| storage | um2 per bit | source |
|---|---|---|
| flip-flops | **49.0** | measured from the UART harden (24 flops, 1175.7 um2) |
| SRAM macro | **4-7** | computed from the PDK LEF dimensions |

**~10x denser.** For 16-bit instructions:

| macro | instructions | area | % of 8x4 usable (735,154 um2) | size |
|---|---|---|---|---|
| `1P_256x16` | 256 | 28,127 um2 | 3.8% | 236.8 x 118.8 |
| `1P_512x16` | **512** | 45,309 um2 | **6.2%** | 236.8 x 191.3 |
| `1P_1024x16` | 1024 | 79,674 um2 | 10.8% | 236.8 x 336.5 |

All fit inside 8x4, 6x4, even 8x2. In flip-flops, 512x16 would cost 401,408 um2 --
**55% of the whole budget**. PIO has 32 instructions shared across 4 state machines;
512 for 6% of the die is the single biggest structural advantage available here.

Dual-port (`2P_*`) macros exist at roughly 2x the area -- relevant if two programs
must fetch on the same cycle (PIO needed a 1-write/4-read instruction memory for this).

## Integration: five undocumented blockers

Each is one line in a config file. None is documented as being about SRAM.
Tiny Tapeout's own memory page concedes "IHP macro integration remains non-trivial".

### 1. Yosys cannot parse the vendor Verilog model
`libs.ref/sg13cmos5l_sram/verilog/*.v` contains `specify` blocks with `$setuphold`
and empty argument slots (`,,,`). Yosys: `syntax error, unexpected ','`.
That file is a *simulation* model. Synthesis only needs the ports.

### 2. Verilator still needs the module to exist
Removing the model entirely makes lint fail -- it cannot find the module.

**Fix for 1 and 2:** a blackbox stub (`src/sram_blackbox.v`) -- port declarations
only, `(* blackbox *)`, with `verilator lint_off UNDRIVEN/UNUSEDSIGNAL`. Reference it
via `EXTRA_VERILOG_MODELS`. Real timing comes from `.lib`, real geometry from `.lef`.

### 3. Macro power pins are `VDD!` / `VSS!` / `VDDARRAY!`
Note the `!` (global net marker) and that **the memory array has its own supply**.
Two entries are needed:

    "PDN_MACRO_CONNECTIONS": [
      "sram_test_i\\.sram_i VPWR VGND VDD! VSS!",
      "sram_test_i\\.sram_i VPWR VGND VDDARRAY! VSS!"
    ]

Format (from `librelane/scripts/openroad/common/set_global_connections.tcl`):
`<instance regex> <power net> <ground net> <power pin> <ground pin>`.
A non-matching regex is a hard error, so silence means the match worked.

### 4. `FP_PDN_MULTILAYER: 0` makes SRAM impossible
This is the expensive one. TT's `src/config.json` sets it to 0 to save area, in a
file headed "DO NOT EDIT unless you know what you are doing". With a single-layer
PDN, pdngen builds an empty grid for the macro and dies:

    [PDN-0232] The grid "macro - <inst>" (Instance) does not contain any shapes or vias
    [PDN-0233] Failed to generate full power grid

The macro's power pins sit on **Metal4**, which is also `RT_MAX_LAYER` (a TT tile may
not route above it) and the PDN's vertical strap layer. A grid needs two layers.

Setting `PDN_MULTILAYER` yourself does **not** work -- TT's `FP_PDN_MULTILAYER` key
resolves later and wins. Edit *their* line to 1.

### 5. `MAGIC_DRC_USE_GDS: true` DRCs the macro's internals
Default true, so Magic flattens the GDS and checks IHP's hand-designed SRAM against
a tech file that cannot interpret it: **3,491,542 DRC errors**, all inside the macro's
footprint. Setting `MAGIC_DRC_USE_GDS: false` checks the DEF view, where the macro is
an abstract outline: **6,004**. The macro is foundry-provided and already clean.

### 6. (open) Multilayer PDN trespasses on TopMetal1
Enabling multilayer puts horizontal straps on the default `PDN_HORIZONTAL_LAYER`,
which is **TopMetal1** -- part of TT's chip-level grid and edge seal, not the tile's
to use. Result: `EdgeSeal-TopMetal1 width < 3.5um (Seal.a)` plus wide-metal spacing
violations (M1.f, M3.f) and min-area (M2.d).

Attempted fix: keep both strap layers inside the tile's budget --
`PDN_HORIZONTAL_LAYER: Metal3`, `PDN_VERTICAL_LAYER: Metal4`. **This did not work
either**, failing differently:

    [PDN-0179] Unable to repair all channels

So there are three distinct PDN outcomes, none clean:

| config | result |
|---|---|
| single layer (TT default) | `PDN-0233` empty macro grid, flow dies at stage 21 |
| multilayer, TopMetal1 (LibreLane default) | full GDS, but 6,004 DRC errors incl. `EdgeSeal-TopMetal1` |
| multilayer, Metal3 + Metal4 | `PDN-0179` cannot repair channels |

### The mechanism (from kdp1965/ihp-um-janestreet-prism, Apache 2.0)

Their README states the cause:

> The single-layer Tiny Tapeout PDN cannot reach the macros' Metal4 power pins on its own
> (**pdngen carves its stripes around macros**), so the flow gets one extra step,
> `Project.ExtendPowerStripes` (`odb_stripes.py`), that draws the tile stripes across each
> macro's pin columns.

- `librelane_plugin_*` modules on the Python path are auto-imported by LibreLane;
  `python -m librelane` runs from the repo root, which `tt_tool.py --harden` does.
- `"meta": {"substituting_steps": {"+OpenROAD.GeneratePDN": "Project.ExtendPowerStripes"}}`
  inserts the step after the PDN generator.
- Their PDN numbers: `FP_PDN_VOFFSET 6.15`, `FP_PDN_VPITCH 44.96` (= 4 x the SRAM's
  11.24 um power-column pitch), `VSPACING 3.52`, `VWIDTH 2.1`, `FP_PDN_MULTILAYER 0`.
- SRAM placed flush left at `(3.36, 3.78)` orientation `FS`.

## What was achieved here

- **8x4 on CMOS5L obtained.** `git clone -b cmos-8x4 https://github.com/kdp1965/tt-support-tools tt`
  has `8x4: "0 0 1724.16 710.64"` and `tt_block_8x4_pgvdd.def`. This closes the tile-size
  issue outright.
- **The plugin works.** With `PDN_CONNECT_MACROS_TO_GRID: false` the flow reaches **stage 50
  of 80** -- placement, CTS and routing all complete -- and the stripe step does its job:

      sram_test_i.sram_i: VPWR stripe at x=233.83 moved +0.67 um onto a column
      sram_test_i.sram_i: array L: 2 pairs, band: 2 pairs, array R: 3 pairs;
                          VPWR 7 / VGND 7 stripes for the 6 / 6 tile stripes crossing the macro

  The physical power connection is genuinely there.

## The one remaining blocker: a catch-22

`PDN_CONNECT_MACROS_TO_GRID` gates **both** behaviours, in
`librelane/scripts/openroad/common/set_global_connections.tcl`:

    if { $::env(PDN_CONNECT_MACROS_TO_GRID) == 1 &&
         [info exists ::env(PDN_MACRO_CONNECTIONS)]} {   ... add_global_connection ... }

| setting | outcome |
|---|---|
| `true` | pdngen builds a macro grid, finds no shapes, **`PDN-0233`** kills the flow at stage 21 |
| `false` | flow runs to stage 50, stripes drawn correctly, but the macro's `VDD!`/`VSS!`/`VDDARRAY!` iterms are **logically unconnected** -> "2 critical disconnected pins" |

Verified directly against the ODB:

    macro: sram_test_i.sram_i -> RM_IHPSG13_1P_512x32_c2_bm_bist
    UNCONNECTED:  VSS!  VDD!  VDDARRAY!

Their config comment says they hit the same thing and live with it:

> **"pdngen's connectivity check runs before flow.py's stripe step bridges the macro pins;
> LVS is the verdict"**

So they have a way to make the pdngen complaint non-fatal that is not in their `src/config.json`
-- most likely in their `flow.py` or a `tt-support-tools` fork difference.

### Everything tried, all failing at `PDN-0233` unless noted

| attempt | result |
|---|---|
| single-layer PDN (TT default) | PDN-0233 |
| `FP_PDN_MULTILAYER: 1` (TopMetal1 straps) | full GDS, 6,004 DRC errors incl. `EdgeSeal-TopMetal1` |
| multilayer with Metal3 + Metal4 | `PDN-0179` cannot repair channels |
| 8-position placement sweep, 50 um pitch | identical failure at all 8 |
| 4-position sweep on the correct 11.24 um grid | identical failure at all 4 |
| 512x16 -> 512x32 (their exact macro + position) | PDN-0233 |
| `PDN_SKIPTRIM: true` | PDN-0233 |
| `PDN_CONNECT_MACROS_TO_GRID: false` | stage 50, pins logically unconnected |

### Next action: ask, do not guess

Open an issue on <https://github.com/kdp1965/ihp-um-janestreet-prism> or ask on the Tiny
Tapeout Discord. The precise question:

> With `PDN_MACRO_CONNECTIONS` set and `PDN_CONNECT_MACROS_TO_GRID` at its default, pdngen
> builds an empty macro grid and dies with PDN-0233 before `ExtendPowerStripes` can run.
> Setting it false avoids that but also skips `add_global_connection`, leaving `VDD!`/`VSS!`/
> `VDDARRAY!` logically unconnected. How do you get past pdngen's connectivity check?

They have solved this. It is one reply, not another day of guessing.

## Bottom line

- **Sizing: settled.** 512 x 32 = 2 KB for 10.8% of the die, ~10x denser than flip-flops.
- **Integration: one question away.** Everything else works.
- **Fallback:** instruction memory in flip-flops at 49 um2/bit -- roughly 100-200
  instructions for ~25% of the die. Still several times PIO's 32.

**Phase 3 should treat instruction memory size as a parameter, not an assumption.**
