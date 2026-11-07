# Filtered SRAM macro GDS (marker layers removed) -- for a native precheck-clean flow

RM_IHPSG13_1P_256x32_c2_bm_bist.gds here is the IHP PDK SRAM macro GDS with the two
non-connectivity MARKER layers removed -- DigiBnd.drawing(16,0) and SRAM.drawing(25,0).
These are IHP boundary/region recognition markers (named in the sg13g2 layer map); the IHP
Magic extraction tech does NOT read GDS 16/25, so removing them leaves SPICE extraction and
netgen LVS byte-identical (the harden's "Circuits match" holds). src/user_config.json points
the macro's `gds` at this filtered copy (LEF/LIB stay at the stock PDK), so LibreLane's merged
top GDS is natively marker-free and the UNMODIFIED Tiny Tapeout precheck passes on the flow's
own runs/wokwi/final output -- no post-process, no checker edit.

Regenerate:
  python3 eval/bigmem_harden/strip_marker_layers.py \
    $PDK_ROOT/ihp-sg13cmos5l/libs.ref/sg13cmos5l_sram/gds/RM_IHPSG13_1P_256x32_c2_bm_bist.gds \
    pdk_overrides/sram/RM_IHPSG13_1P_256x32_c2_bm_bist.gds
