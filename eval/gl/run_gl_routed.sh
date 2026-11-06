#!/usr/bin/env bash
# run_gl_routed.sh -- E21 ROUTED post-PnR SDF gate-level simulation (eval/gl).
#
# Difference from run_gl.sh: that flow back-annotates CELL/gate delays only
# (interconnect = 0, a synth-netlist SDF). THIS flow back-annotates the FINAL
# ROUTED post-PnR SDF from the LibreLane sign-off run (runs/wokwi), which carries
# the routed INTERCONNECT (parasitic RC) delays too -- the routed-interconnect GL
# confirmation E21 asked for. Uses the FINAL ROUTED gate netlist
# (runs/wokwi/final/nl/*.nl.v, sg13cmos5l cells). Firmware loads through the real
# SPI loader pins, so the flat routed netlist needs no hierarchical force.
#
# Three things make it work under Icarus:
#   1. the routed netlist uses sg13cmos5l_* cells -> sanitize those models;
#   2. the OpenROAD routed SDF uses min::max triples + 33k conditional COND paths
#      Icarus can't parse -> normalize (postprocess_sdf_routed.py): collapse :: to
#      the late value, drop COND (unconditional cell models already match), KEEP
#      all INTERCONNECT RC entries;
#   3. iverilog -ginterconnect so INTERCONNECT delays annotate; and a proper
#      power-on RESET-HOLD (64 cyc rst_n low + 32 cyc settle) before load so reset
#      propagates through the interconnect-delayed netlist (A7 proves a defined
#      state after synchronous rst_n; prog_mem is defined by the SPI load).
#
# Additive: reads only from runs/wokwi/final/ (never writes there); artefacts in
# eval/gl/build_routed, logs in eval/gl/logs.
set -u
ROOT=/Users/barsat/PE-Chip
GL=$ROOT/eval/gl
BUILD=$GL/build_routed
LOGS=$GL/logs
CMOS5L_SRC=/Users/barsat/pdk-ihp/ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/verilog/sg13cmos5l_stdcell.v
SANE=$BUILD/cmos5l_sane.v
ROUTED_NL=$ROOT/runs/wokwi/final/nl/tt_um_barsat_pe_chip_mt_hs_rx.nl.v
SDFDIR=$ROOT/runs/wokwi/final/sdf
RESULTS=$LOGS/results_routed.txt

mkdir -p "$BUILD" "$LOGS"
cd "$ROOT" || exit 1
source "$ROOT/local-flow/env.sh" >/dev/null 2>&1
IVERILOG=$(command -v iverilog); VVP=$(command -v vvp)
: > "$RESULTS"
say(){ echo "[run_gl_routed] $*"; echo "$*" >> "$RESULTS"; }

CORNERS="fast typ slow"
raw_sdf_for(){ case "$1" in
  typ)  echo "$SDFDIR/nom_typ_1p20V_25C/tt_um_barsat_pe_chip_mt_hs_rx__nom_typ_1p20V_25C.sdf" ;;
  fast) echo "$SDFDIR/nom_fast_1p32V_m40C/tt_um_barsat_pe_chip_mt_hs_rx__nom_fast_1p32V_m40C.sdf" ;;
  slow) echo "$SDFDIR/nom_slow_1p08V_125C/tt_um_barsat_pe_chip_mt_hs_rx__nom_slow_1p08V_125C.sdf" ;;
esac; }

say "=== E21 ROUTED post-PnR SDF GL sim (interconnect RC delays back-annotated) ==="
say "netlist: runs/wokwi/final/nl/tt_um_barsat_pe_chip_mt_hs_rx.nl.v (post-route)"
[ -f "$ROUTED_NL" ] || { say "FAIL: routed netlist not found"; exit 1; }

# 1. sanitize cmos5l cell models (drops ifnone/conditional specify Icarus rejects)
python3 -I "$GL/lib/sanitize_models.py" "$CMOS5L_SRC" "$SANE" > "$BUILD/sanitize.log" 2>&1 \
  && say "cmos5l cell models sanitized" || { say "FAIL sanitize"; exit 1; }

# 2. reset-hold UART-RX TB (power-on rst_n hold 4->64 cyc + 32-cyc settle before load)
sed -e 's#repeat (4) @(negedge clk); rst_n = 1; ui_in\[2\] = 0;#repeat (64) @(negedge clk); rst_n = 1; repeat (32) @(negedge clk); ui_in[2] = 0;#' \
    "$GL/tb/pe_uart_gl_tb.v" > "$BUILD/uart_rsthold_tb.v"

# 3. compile once, -ginterconnect so INTERCONNECT RC delays annotate
"$IVERILOG" -g2012 -ginterconnect -DSIM -DFUNCTIONAL -gspecify -DGLSDF \
    -o "$BUILD/uart_rsthold.vvp" "$BUILD/uart_rsthold_tb.v" "$SANE" "$ROUTED_NL" \
    2> "$BUILD/uart_rsthold.ivl.log" \
  && say "compiled routed GL sim (-ginterconnect)" || { say "FAIL compile"; exit 1; }

# 4. per corner: normalize the routed SDF (keep INTERCONNECT) then annotate+run
for c in $CORNERS; do
  python3 -I "$GL/lib/postprocess_sdf_routed.py" "$(raw_sdf_for $c)" "$BUILD/routed_$c.sdf" 2>> "$BUILD/normalize.log"
  ic=$(grep -c '(INTERCONNECT' "$BUILD/routed_$c.sdf")
  "$VVP" "$BUILD/uart_rsthold.vvp" +sdf="$BUILD/routed_$c.sdf" \
      > "$LOGS/e21routed_uart_$c.out" 2> "$LOGS/e21routed_uart_$c.err"
  sdferr=$(grep -ciE "SDF ERROR" "$LOGS/e21routed_uart_$c.out")
  r=$(grep -E "TB_RESULT" "$LOGS/e21routed_uart_$c.out" | head -1)
  say "  [$c] interconnect_RC_delays=$ic sdf_parse_errors=$sdferr :: ${r:-NO RESULT}"
done
say "=== done; routed-SDF GL results in $RESULTS ==="
