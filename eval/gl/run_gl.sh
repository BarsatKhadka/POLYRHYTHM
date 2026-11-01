#!/usr/bin/env bash
# run_gl.sh -- SDF-annotated gate-level simulation flow for PE-Chip (eval/gl).
#
# Advances four checklist items from ONE cell-delay back-annotation flow:
#   E21  whole-chip GL sim with back-annotated gate delays (typ + fast + slow)
#   G6   output edge-placement accuracy (SDF gate vs zero-delay functional)
#   E22  pad-delay envelope (uncharacterised CMOS5L pads, injected 0..600 ns)
#   F7   dynamic power per protocol (OpenSTA activity-based, from a GL VCD)
#
# HONEST SCOPE: the SDF carries CELL / gate delays from the sg13g2 timing library
# only. INTERCONNECT (routed RC) delays are ZERO -- this is NOT a post-route SDF;
# that needs a full LibreLane place+route run. See README.md.
#
# Robust: every step is best-effort; a failure is logged to logs/ and the run
# continues. Nothing under src/ or rtl/ is modified; all build artefacts live in
# eval/gl/build and all logs in eval/gl/logs.
set -u
ROOT=/Users/barsat/PE-Chip
GL=$ROOT/eval/gl
BUILD=$GL/build
LOGS=$GL/logs
LIBDIR=/Users/barsat/pdk-ihp/ihp-sg13g2/libs.ref/sg13g2_stdcell/lib
MODELS=/Users/barsat/pdk-ihp/ihp-sg13g2/libs.ref/sg13g2_stdcell/verilog/sg13g2_stdcell.v
UDP=$ROOT/test/ihp_udp_prims.v
SRC="$ROOT/src/pe_soc.v $ROOT/src/sequencer.v $ROOT/src/pifo.v $ROOT/src/prog_mem_flop.v"
TOP=tt_um_barsat_pe_chip
PY=python3

mkdir -p "$BUILD" "$LOGS"
cd "$ROOT" || exit 1
# env.sh must be sourced from the repo root (resolves tool paths relative to it)
source "$ROOT/local-flow/env.sh" >/dev/null 2>&1
YOSYS=$(command -v yosys); STA=$(command -v sta)
IVERILOG=$(command -v iverilog); VVP=$(command -v vvp)

SANE=$BUILD/sg13g2_models_sane.v
GATE=/tmp/pe_gate.v                 # per the checklist step-1 path
RESULTS=$LOGS/results.txt
: > "$RESULTS"
say(){ echo "[run_gl] $*"; echo "$*" >> "$RESULTS"; }

# corner name -> liberty file (standard-Vdd process corners). macOS bash 3.2
# has no associative arrays, so use a case function.
CORNERS="typ fast slow"
lib_for(){ case "$1" in
  typ)  echo "$LIBDIR/sg13g2_stdcell_typ_1p20V_25C.lib" ;;
  fast) echo "$LIBDIR/sg13g2_stdcell_fast_1p32V_m40C.lib" ;;
  slow) echo "$LIBDIR/sg13g2_stdcell_slow_1p08V_125C.lib" ;;
esac; }

############################ STEP 1: netlist + per-corner SDF ##################
step1(){
  say "=== STEP 1: synth netlist + cell-delay SDF ==="
  # synth once (logic is corner-independent); keep prog_mem as a behavioural
  # memory MACRO (blackbox) -- it is an SRAM/flop-array macro, not random logic,
  # and keeping it behavioural lets its `ifdef SIM zero-init apply in GL sim so a
  # sequencer pc overrun reads NOP instead of gate-level X-pessimism.
  cat > "$BUILD/synth.ys" <<EOF
read_verilog -sv -DSIM $SRC
hierarchy -top $TOP
blackbox prog_mem
hierarchy -top $TOP
flatten
synth -top $TOP -flatten
dfflibmap -liberty $(lib_for typ)
abc -liberty $(lib_for typ)
clean
write_verilog -noattr $GATE
stat
EOF
  "$YOSYS" -q "$BUILD/synth.ys" > "$LOGS/synth.log" 2>&1 \
    && say "  netlist: $GATE ($(grep -c dfrbpq "$GATE") flops, prog_mem kept as macro)" \
    || { say "  FAIL synth (see logs/synth.log)"; return 1; }

  "$PY" -I "$GL/lib/sanitize_models.py" "$MODELS" "$SANE" 2> "$LOGS/sanitize.log" \
    && say "  cell models sanitized -> $(basename "$SANE")" \
    || say "  FAIL model sanitize"

  for c in $CORNERS; do
    cat > "$BUILD/sdf_$c.tcl" <<EOF
read_liberty $(lib_for "$c")
read_verilog $GATE
link_design $TOP
create_clock -period 20 [get_ports clk]
report_checks -path_delay max -digits 3
write_sdf $BUILD/pe_$c.raw.sdf
exit
EOF
    "$STA" -no_init -exit "$BUILD/sdf_$c.tcl" > "$LOGS/sta_$c.log" 2>&1
    local slack
    slack=$(grep -i "slack" "$LOGS/sta_$c.log" | tail -1 | tr -s ' ')
    if [ -f "$BUILD/pe_$c.raw.sdf" ]; then
      "$PY" -I "$GL/lib/postprocess_sdf.py" "$BUILD/pe_$c.raw.sdf" "$BUILD/pe_$c.cells.sdf"
      say "  SDF[$c]: $(grep -c IOPATH "$BUILD/pe_$c.cells.sdf") IOPATHs; max-path $slack"
    else
      say "  FAIL SDF[$c] (see logs/sta_$c.log)"
    fi
  done
  cp "$GATE" "$BUILD/pe_gate.v" 2>/dev/null
}

# compile one GL testbench (netlist + sane models + UDP + behavioural prog_mem)
gl_compile(){ # <tb> <out.vvp> [extra defines...]
  local tb=$1 out=$2; shift 2
  "$IVERILOG" -g2012 -DSIM -DFUNCTIONAL -gspecify -DGLSDF "$@" -o "$out" \
    "$tb" "$UDP" "$SANE" "$GATE" "$ROOT/src/prog_mem_flop.v" 2> "${out%.vvp}.ivl.log"
}
# compile one functional (RTL) testbench
rtl_compile(){ local tb=$1 out=$2; shift 2
  "$IVERILOG" -g2012 -DSIM "$@" -o "$out" "$tb" $SRC 2> "${out%.vvp}.ivl.log"; }

############################ STEP 2: E21 GL sim per corner #####################
# derive SDF-annotated copies of the committed whole-chip TBs (no repo edits)
derive_e21_tb(){ # <rtl_tb> <out>
  sed -e 's#\(\.ena(1.b1), \.clk(clk), \.rst_n(rst_n));\)#\1\n`ifdef GLSDF\n  reg [1023:0] _sdf; initial if ($value$plusargs("sdf=%s",_sdf)) $sdf_annotate(_sdf,dut);\n`endif#' \
      "$1" > "$2"
}
step2(){
  say ""; say "=== STEP 2 (E21): whole-chip GL sim, back-annotated gate delays ==="
  derive_e21_tb "$ROOT/rtl/pe_soc_setm_tb.v" "$BUILD/setm_gl_tb.v"
  derive_e21_tb "$ROOT/rtl/pe_soc_wrap_tb.v" "$BUILD/wrap_gl_tb.v"
  tb_for(){ case "$1" in
    setm) echo "$BUILD/setm_gl_tb.v" ;;
    wrap) echo "$BUILD/wrap_gl_tb.v" ;;
    uart) echo "$GL/tb/pe_uart_gl_tb.v" ;;
  esac; }
  for name in setm wrap uart; do
    gl_compile "$(tb_for $name)" "$BUILD/${name}_gl.vvp" || { say "  [$name] FAIL compile"; continue; }
    for c in $CORNERS; do
      [ -f "$BUILD/pe_$c.cells.sdf" ] || { say "  [$name/$c] no SDF"; continue; }
      "$VVP" "$BUILD/${name}_gl.vvp" +sdf="$BUILD/pe_$c.cells.sdf" \
        > "$LOGS/e21_${name}_$c.out" 2> "$LOGS/e21_${name}_$c.err"
      local r sdferr
      r=$(grep -E "TB_RESULT" "$LOGS/e21_${name}_$c.out" | head -1)
      sdferr=$(grep -c "SDF ERROR" "$LOGS/e21_${name}_$c.err")
      say "  [$name/$c] sdf_errors=$sdferr :: ${r:-NO RESULT}"
    done
  done
}

############################ STEP 3: G6 edge accuracy ##########################
step3(){
  say ""; say "=== STEP 3 (G6): output edge-placement accuracy (gate vs functional) ==="
  rtl_compile "$GL/tb/pe_g6_tb.v" "$BUILD/g6_rtl.vvp" || { say "  FAIL g6 rtl compile"; return; }
  gl_compile  "$GL/tb/pe_g6_tb.v" "$BUILD/g6_gl.vvp"  || { say "  FAIL g6 gl compile"; return; }
  "$VVP" "$BUILD/g6_rtl.vvp" +vcd="$BUILD/g6_func.vcd" > "$LOGS/g6_func.out" 2>&1
  for c in $CORNERS; do
    [ -f "$BUILD/pe_$c.cells.sdf" ] || continue
    "$VVP" "$BUILD/g6_gl.vvp" +sdf="$BUILD/pe_$c.cells.sdf" +vcd="$BUILD/g6_gl_$c.vcd" \
      > "$LOGS/g6_gl_$c.out" 2>/dev/null
    say "  --- G6 corner $c (bit period 800 ns) ---"
    "$PY" -I "$GL/lib/edge_error.py" "$BUILD/g6_func.vcd" "$BUILD/g6_gl_$c.vcd" 800 uo_out 0 \
      2>&1 | sed 's/^/    /' | tee -a "$RESULTS" >/dev/null
  done
}

############################ STEP 4: E22 pad envelope ##########################
step4(){
  say ""; say "=== STEP 4 (E22): pad-delay envelope (UART-RX decode, pads uncharacterised) ==="
  # sweep injected input+output pad delay; functional run (pad delay dominates the
  # sub-ns cell delay, and the decode check needs the internal FIFO which is only
  # probeable on RTL). Two calibration offsets: 0 and half-bit (400 ns).
  for cal in 0 400; do
    say "  calibration offset CAL=$cal ns:"
    local lastpass=-1 firstfail=-1
    for pad in 0 10 20 50 100 200 300 350 380 400 450 600 700 780 800; do
      rtl_compile "$GL/tb/pe_e22_tb.v" "$BUILD/e22.vvp" -DPAD_NS=$pad -DCAL_NS=$cal \
        || { say "    PAD=$pad FAIL compile"; continue; }
      local r
      r=$("$VVP" "$BUILD/e22.vvp" 2>/dev/null | grep "E22")
      say "    $r"
      if echo "$r" | grep -q "RESULT=PASS"; then lastpass=$pad; else
        [ $firstfail -lt 0 ] && firstfail=$pad; fi
    done
    say "    -> envelope(CAL=$cal): PASS up to ${lastpass} ns, first FAIL at ${firstfail} ns"
  done
}

############################ STEP 5: F7 power ##################################
step5(){
  say ""; say "=== STEP 5 (F7): dynamic power per protocol (activity-based, from GL VCD) ==="
  # use the G6 edge-train VCD as the per-protocol activity source.
  for c in $CORNERS; do
    [ -f "$BUILD/g6_gl_$c.vcd" ] || { say "  [power/$c] no VCD"; continue; }
    cat > "$BUILD/pwr_$c.tcl" <<EOF
read_liberty $(lib_for "$c")
read_verilog $GATE
link_design $TOP
create_clock -period 20 [get_ports clk]
read_power_activities -scope pe_g6_tb/dut -vcd $BUILD/g6_gl_$c.vcd
report_power
exit
EOF
    "$STA" -no_init -exit "$BUILD/pwr_$c.tcl" > "$LOGS/power_$c.log" 2>&1
    local tot
    tot=$(grep -iE "^Total " "$LOGS/power_$c.log" | tail -1 | tr -s ' ')
    say "  [power/$c] $tot"
  done
  # per-thread scaling estimate (from eval/scaling: area_mt(N) ~= 93k + 86.8k*N um2)
  say "  per-thread estimate: see README F7 (scales measured single-thread dynamic"
  say "    power by the 86.8k-um2/thread cell-count slope from eval/scaling)."
}

############################ run everything ###################################
step1; step2; step3; step4; step5
say ""; say "DONE. Summary: $RESULTS"
echo "[run_gl] complete -- see $RESULTS"
