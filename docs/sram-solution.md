# Getting SRAM onto a Tiny Tapeout CMOS5L tile

**Solved.** 2 KB of real SRAM (`RM_IHPSG13_1P_512x32_c2_bm_bist`) placed, routed and
LVS-clean inside an 8x4 tile.

The blocker was a catch-22 in LibreLane, and the fix is ~50 lines of our own ODB step.

## The catch-22

`librelane/scripts/openroad/common/set_global_connections.tcl`:

    if { $::env(PDN_CONNECT_MACROS_TO_GRID) == 1 &&
         [info exists ::env(PDN_MACRO_CONNECTIONS)]} {  ... add_global_connection ... }

**One flag controls two unrelated things**, and on a TT tile they conflict:

| `PDN_CONNECT_MACROS_TO_GRID` | physical | logical | outcome |
|---|---|---|---|
| `true` (default) | pdngen builds a macro grid | global connections made | grid comes out empty on a single-layer PDN -> **PDN-0233**, flow dies at stage 21 |
| `false` | no macro grid | **no global connections** | flow runs, but macro power pins are floating -> "critical disconnected pins" |

Why the grid is empty: a TT tile has a **single-layer PDN** (Metal4 stripes, no horizontal
straps, because TopMetal1/2 belong to TT's chip-level grid), and **pdngen deliberately trims
its stripes around macros**. So nothing ever crosses the macro's Metal4 power pins.

Placement cannot fix this. Verified: 8 positions across a 50 um pitch, then 4 positions on
the correct 11.24 um column grid -- twelve runs, identical failure every time.

## The fix: split the two jobs

Turn the flag **off**, then supply each half separately with a plugin step:

1. **Physical** -- `Project.ExtendPowerStripes` (from
   <https://github.com/kdp1965/ihp-um-janestreet-prism>, Apache 2.0) redraws the tile's
   Metal4 stripes straight across the macro's power columns, full core height.
2. **Logical** -- `Project.ConnectMacroPower` (ours, `odb_connect_macro_power.py`) walks
   every hard macro and attaches its POWER/GROUND iterms to the VPWR/VGND nets:

       VDD! -> VPWR    VDDARRAY! -> VPWR    VSS! -> VGND

LibreLane auto-imports any `librelane_plugin_*` module on the Python path, and
`tt_tool.py --harden` runs `python -m librelane` from the repo root, so both are picked up
with nothing installed. Chain them in `src/config.json`:

    "meta": { "flow": "Classic", "substituting_steps": {
        "+OpenROAD.GeneratePDN":            "Project.ExtendPowerStripes",
        "+Project.ExtendPowerStripes":      "Project.ConnectMacroPower" } }

An OdbpyStep script **must** end with its click entry point, or it silently produces no
output and the next step fails on a missing `.odb`:

    if __name__ == "__main__":
        connect()

## Complete config delta from the TT template

    PDN_CONNECT_MACROS_TO_GRID  false      # else PDN-0233 (see above)
    MAGIC_DRC_USE_GDS           false      # else Magic DRCs the SRAM internals: 3,491,542 errors
    RUN_MAGIC_DRC               0          # Magic has no notion of the SRAM bit cells
    RUN_KLAYOUT_DRC             1          # the deck TT precheck actually runs
    FP_PDN_VOFFSET              6.15       # first VPWR stripe at 9.03 um
    FP_PDN_VPITCH               44.96      # = 4 x the SRAM's 11.24 um power-column pitch
    FP_PDN_VSPACING             3.52
    FP_PDN_VWIDTH               2.1
    FP_PDN_MULTILAYER           0          # keep TT's default; the plugin does the work
    FP_MACRO_HORIZONTAL_HALO    2.0
    FP_MACRO_VERTICAL_HALO      0.48
    ERROR_ON_PDN_VIOLATIONS     0
    ERROR_ON_ILLEGAL_OVERLAPS   0
    DIODE_CELL                  "sg13cmos5l_antennanp/A"
    + MACROS, PDN_MACRO_CONNECTIONS, EXTRA_VERILOG_MODELS (blackbox stub), meta

Macro placed flush left at **(3.36, 3.78)** orientation **FS** -- x on the 11.24 um column
grid, y on a 3.78 um row boundary.

## Other landmines, in order of discovery

1. **Yosys cannot parse the vendor Verilog model** -- `specify` blocks with `$setuphold`
   and empty argument slots. That file is for simulation.
2. **Verilator still needs the module to exist.** Both are solved by a port-only blackbox
   stub (`src/sram_blackbox.v`) with `(* blackbox *)` and lint pragmas, referenced through
   `EXTRA_VERILOG_MODELS`. Do **not** also list it in `info.yaml` `source_files` -- that is
   a duplicate module definition.
3. **Three power pins, not two**: `VDD!`, `VSS!`, **`VDDARRAY!`** -- the bit-cell array has
   its own supply. Note the `!` (global net marker).
4. **512x16 does not work; 512x32 does.** The x16 has only 3 power columns bunched at one
   end of its 236.8 um width; the x32 spreads ~19 columns across 416.64 um, so the stripes
   have somewhere to land. Use the x32.
5. `netgen` writes those `!` pin names into its LVS JSON with an invalid escape (`\VDD!`),
   which crashes `librelane.steps.netgen`. The prism plugin monkey-patches `json.loads` to
   repair it -- another reason to load their module.

## Result

    all 74 stages, GDS produced
    design__critical_disconnected_pin__count   0
    design__lvs_error__count                   0
    design__lvs_unmatched_pin__count           0
    design__lvs_unmatched_net__count           0
    antenna__violating__nets                   0

**LVS clean: the netlist matches the layout, so the SRAM is genuinely wired into the chip.**

## Budget

| | um2/bit | 512 x 32 bits (2 KB) | % of 8x4 usable (735,154 um2) |
|---|---|---|---|
| flip-flops | 49.0 (measured) | 802,816 um2 | 109% -- does not fit |
| `1P_512x32` SRAM | ~4.9 | 79,720 um2 | **10.8%** |

**2 KB of program memory for ~11% of the die.** PIO gets 32 instructions shared across four
state machines. Phase 3 can assume real memory.
