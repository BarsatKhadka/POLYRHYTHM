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

### Correction: macros DO work on TT tiles

An existing Jane Street competition entry, <https://github.com/kdp1965/ihp-um-janestreet-prism>,
places custom macros on IHP CMOS5L through this same flow -- **with power pins also on
Metal4**. So the Metal4 ceiling is not a wall. The difference is pin *geometry*:

| | kdp1965 `CFGMEM_IHP16` | IHP `1P_512x16` SRAM |
|---|---|---|
| size | 331.2 x 86.9 um | 236.8 x 191.3 um |
| Metal4 shapes per rail | ~8, spread across the macro | 2 RECTs, clustered |
| pin extent | distributed | only the bottom 38.8 um of a 191 um tall macro |
| names | `VPWR` / `VGND` (match TT's nets) | `VDD!` / `VSS!` / `VDDARRAY!` |

The SRAM's power pins are short vertical stubs:

    RECT 229.73 0 232.54 38.825
    RECT 218.49 0 221.30 38.825
    RECT 207.25 0 210.06 38.825

x is confined to roughly 207-232 of a 236.8-wide macro, y only 0-38.8 of 191.3 tall.
TT's vertical Metal4 straps are on a **50 um pitch**, so a strap must land inside that
~25 um window for the macro to get power at all.

**=> Macro placement position is the likely fix, not the PDN layer choice.** The
`[500, 250]` used here was a guess. Next step is a placement sweep: vary the macro x/y
so the power stubs sit directly under a strap. That is also why kdp1965 hand-places at
precise coordinates like `537.11, 3.78` rather than round numbers.

It also explains why they built *custom* macros rather than using IHP's SRAM: a macro you
harden yourself gets power pins where you want them -- distributed, named to match TT's
nets, aligned to the grid. The cost is having to build and verify it.

**If a placement sweep does not resolve it, ask the Tiny Tapeout Discord**, with the
above as the diagnosis.
It is a real conflict between "a macro needs a two-layer PDN" and "a TT tile may only
use up to Metal4, because TopMetal1/2 belong to the chip-level grid". Someone who has
shipped an IHP SRAM on a TT shuttle will know the intended strap configuration, and
guessing further is a poor use of solo hours.

Other things to try, in rough order of promise:
- find a TT project that has actually taped out with an IHP SRAM and copy its config
- tune `FP_MACRO_HORIZONTAL_HALO` / `FP_MACRO_VERTICAL_HALO` and the strap pitch/width
  so pdngen can form channels around the macro
- move the macro so its power pins land under existing straps
- ask whether TT's tile template is expected to support macros at all at 6x4

## Status

- Flow reaches **all 72 stages and emits a GDS** with the macro placed and routed.
- Remaining blocker is DRC-clean-ness of the PDN straps, not placement or routing.
- Fallback if unresolved: smaller instruction memory in flip-flops (~49 um2/bit), which
  would cap programs at roughly 100-200 instructions instead of 512. Still 3-6x PIO,
  but it would cost ~25% of the die instead of 6%.

## Config diff from the TT template

    FP_PDN_MULTILAYER    0 -> 1
    MAGIC_DRC_USE_GDS    (default true) -> false
    PDN_HORIZONTAL_LAYER (default TopMetal1) -> Metal3
    PDN_VERTICAL_LAYER   Metal4
    + MACROS, PDN_MACRO_CONNECTIONS, EXTRA_VERILOG_MODELS
    + FP_MACRO_HORIZONTAL_HALO 2.0, FP_MACRO_VERTICAL_HALO 0.48
    + ERROR_ON_PDN_VIOLATIONS 0
