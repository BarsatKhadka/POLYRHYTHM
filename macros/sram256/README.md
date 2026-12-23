# Vendored IHP SRAM macro (unmodified) for CI

The UNMODIFIED IHP `RM_IHPSG13_1P_256x32_c2_bm_bist` macro views (GDS with its marker layers
intact, LEF, and typ/slow/fast liberty), copied verbatim from the open sg13cmos5l PDK
(`libs.ref/sg13cmos5l_sram/`). Vendored so the Tiny Tapeout CI harden can find the macro
without the PDK install shipping the SRAM library. Nothing here is stripped or edited --
precheck allow-lists the macro's DigiBnd/SRAM marker layers (tt-support-tools PR #187).
