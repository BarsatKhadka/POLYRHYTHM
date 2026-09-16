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

### RESOLVED: the fix is a post-PDN plugin step, not a config setting

<https://github.com/kdp1965/ihp-um-janestreet-prism> (Apache 2.0, another Jane Street
entry) solves this, and uses the **same PDK SRAM family** (`RM_IHPSG13_1P_512x32_c2_bm_bist`).
Their README states the cause exactly:

> The single-layer Tiny Tapeout PDN cannot reach the macros' Metal4 power pins on its own
> (**pdngen carves its stripes around macros**), so the flow gets one extra step,
> `Project.ExtendPowerStripes` (`odb_stripes.py`), that draws the tile stripes across each
> macro's pin columns.

**pdngen deliberately trims stripes around macros.** That is why the placement sweep found
nothing -- no macro position can work, because no stripe ever crosses a macro by design.

Their mechanism:
- `odb_stripes.py` -- an ODB step that draws each macro's VPWR/VGND pin columns as
  full-height tile stripes, bridging the gap and landing on the macro pins. It even
  special-cases these exact pins:
  `SRAM_PINS = {"VPWR": ("VDD!", "VDDARRAY!"), "VGND": ("VSS!",)}`
- `librelane_plugin_prism_pdn.py` -- LibreLane auto-imports any `librelane_plugin_*`
  module on the Python path; running `python -m librelane` from the repo root (which is
  what `tt_tool.py --harden` does) puts the root on that path
- `meta.substituting_steps` in `src/config.json` inserts the step after
  `OpenROAD.GeneratePDN`

Their alignment numbers, which otherwise have to be reverse-engineered:

    tile stripes      44.96 um pitch, 5.62 um between VPWR and VGND
    FP_PDN_VOFFSET    6.15  -> first VPWR stripe at 9.03 um
    IHP SRAM columns  4 x 11.24 um
    place the SRAM at x = 3.36 + 11.24i um, on row boundaries (n x 3.78 um)

The `[500, 250]` used here is wrong on both axes.

### RESOLVED: 8x4 on CMOS5L exists

`kdp1965/tt-support-tools` branch **`cmos-8x4`** adds what upstream lacks:
`8x4: "0 0 1724.16 710.64"` in `tech/ihp-sg13cmos5l/tile_sizes.yaml` plus
`tt_block_8x4_pgvdd.def`. Clone with:

    git clone -b cmos-8x4 https://github.com/kdp1965/tt-support-tools tt

This closes the other open issue in ROADMAP.md.

### Progress with `PDN_CONNECT_MACROS_TO_GRID: false`

Setting this stops pdngen building the empty macro grid, and the flow then reaches
**stage 49** and fails only with `2 critical disconnected pins` -- i.e. everything places
and routes; only the macro's power connection is missing. That is exactly the gap the
ExtendPowerStripes step fills.

## Status

- Sizing: **settled**. 512 instructions for 6.2% of the die.
- Integration: **solved upstream by another entrant**, Apache 2.0, same SRAM family.
- Remaining work is adoption, not discovery.
