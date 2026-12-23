# bm SRAM-transceiver — Tiny Tapeout precheck (the legal, macro-native path)

The submission instantiates the **unmodified IHP PDK SRAM macro**
`RM_IHPSG13_1P_256x32_c2_bm_bist` (src/user_config.json → `MACROS.gds` points at the stock
`pdk_dir::libs.ref/sg13cmos5l_sram/gds/...`). The hardened GDS therefore contains the macro
exactly as IHP ships it — including its two non-connectivity marker layers
`DigiBnd.drawing` (16/0) and `SRAM.drawing` (25/0). **We do not strip or modify anything.**

Running the official TT precheck on `runs/wokwi/final/gds/tt_um_barsat_pe_chip_mt_hs_rx_bm.gds`:

```
INFO: Precheck passed! 🎉
```

All nine checks pass: KLayout SG13CMOS5L DRC, pin-label-overlap, zero-area, KLayout checks,
pin, boundary, **layer**, cell-name, analog-pin. LVS is clean (`netgen`: "Circuits match
uniquely"); timing is met at all three PVT corners.

## The two things the precheck needs for an SRAM-macro design

Both are standard, upstream-blessed accommodations for macro-bearing IHP designs — not changes
to our GDS:

1. **Allow the SRAM marker layers.** The stock stdcell layer allow-list omits the macro's
   `DigiBnd.drawing` (16/0) and `SRAM.drawing` (25/0). Tiny Tapeout merged
   [`tt-support-tools` PR #187](https://github.com/TinyTapeout/tt-support-tools/pull/187)
   ("Allow SRAM and DigiBnd layers in SG13CMOS5L precheck") to add them to the allow-list.
   Keeping these layers is the **correct** behaviour: the IHP DRC deck uses the SRAM marker to
   apply SRAM-specific rules (see [gdscheck PR #47](https://github.com/aesc-silicon/gdscheck/pull/47)),
   so stripping them would get the macro checked under the wrong rules. This is the same path
   Ken Pettit's PRISM entry (`kdp1965/ihp-um-janestreet-prism`) uses to fly IHP SRAM macros.
   Our local precheck clone is older than the merge, so we add the two layers by numeric tuple
   in `tt/precheck/tech_data.py` (`valid_layers_ihp_sg13cmos5l`); the official CI already has
   them by name.

2. **`nproc` shim (macOS only).** The sky130-derived `pin_label_purposes_overlapping_drawing`
   DRC script calls GNU `nproc`, which macOS lacks. `local-flow/shims/nproc` provides it
   (`sysctl -n hw.ncpu`). On the Linux CI shuttle this is a non-issue.

## Why this replaces the old strip approach

An earlier revision stripped the two marker layers so the *stock* precheck would pass
unmodified. That was the wrong fix — the markers are load-bearing for the IHP DRC deck's
SRAM-rule selection. The legal path keeps the unmodified macro and relies on the (now official)
allow-list. `eval/bigmem_harden/strip_marker_layers.py` is retired.
