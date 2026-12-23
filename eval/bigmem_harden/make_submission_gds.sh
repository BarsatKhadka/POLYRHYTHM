#!/usr/bin/env bash
# Submission flow for the bm SRAM transceiver -- the LEGAL, macro-native path.
#
# The design instantiates the UNMODIFIED IHP PDK SRAM macro
# (RM_IHPSG13_1P_256x32_c2_bm_bist); src/user_config.json points MACROS->gds at the stock
# pdk_dir path, so the hardened GDS contains the macro exactly as IHP ships it, including its
# two non-connectivity marker layers DigiBnd.drawing (16/0) and SRAM.drawing (25/0). We do NOT
# strip anything. (The earlier strip_marker_layers.py path is retired -- those markers tell the
# IHP DRC deck "this is SRAM", so removing them is wrong; see PRECHECK.md.)
#
# Precheck accepts those two marker layers via the official allow-list, merged upstream as
# TinyTapeout/tt-support-tools PR #187 ("Allow SRAM and DigiBnd layers in SG13CMOS5L precheck").
#
#   harden:   python tt/tt_tool.py --harden --ihp --no-docker     # -> runs/wokwi/final/gds/<top>.gds
#   precheck: (from tt/precheck) python precheck.py --gds <that gds> --tech ihp-sg13cmos5l
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
TOP=tt_um_barsat_pe_chip_mt_hs_rx_bm
echo "harden: python tt/tt_tool.py --harden --ihp --no-docker"
echo "the hardened runs/wokwi/final/gds/$TOP.gds IS the submission GDS (macro markers kept)."
echo "precheck passes with the SRAM/DigiBnd layers whitelisted (PR #187); see eval/bigmem_harden/PRECHECK.md"
