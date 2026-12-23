# RETIRED — filtered SRAM macro override (no longer used)

This directory previously held a copy of the IHP SRAM macro GDS with its DigiBnd/SRAM marker
layers removed, used to pass the stock precheck without a layer allow-list. That approach is
retired: it is wrong to strip those markers (the IHP DRC deck uses them to select SRAM rules).

The submission now points src/user_config.json at the UNMODIFIED stock PDK macro
(`pdk_dir::libs.ref/sg13cmos5l_sram/gds/RM_IHPSG13_1P_256x32_c2_bm_bist.gds`) and relies on the
official precheck allow-list (tt-support-tools PR #187). See eval/bigmem_harden/PRECHECK.md.
