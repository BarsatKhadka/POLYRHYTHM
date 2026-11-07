#!/usr/bin/env bash
# FULL RTL == routed gate-netlist equivalence (LEC) for the signed-off four-thread transceivers,
# via ABC dprove. This is the strong form: gold = RTL, gate = the ACTUAL post-PnR sg13cmos5l
# netlist (runs/.../final/nl/*.nl.v), expanded to generic logic through the PDK liberty cell
# functions (read_liberty WITHOUT -lib -> synthesizable logic per cell). Physical-only cells
# (fill/decap/antenna) are deleted; the 256x32 SRAM macro is modelled identically on both sides
# by rtl/sram256_behav_sim.v (its characterised function; LVS separately binds the macro instance
# to the GDS). Combined with LVS (netlist==layout), this closes RTL -> ... -> GDS as a proof.
#   run: bash formal/equiv_routed.sh      PASS = "Networks are equivalent" for each.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"
export PATH="$ROOT/_opam/bin:/opt/homebrew/bin:$PATH"
YS=/opt/homebrew/bin/yosys; ABC=/opt/homebrew/bin/yosys-abc
LIB=/Users/barsat/pdk-ihp/ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/lib/sg13cmos5l_stdcell_typ_1p50V_25C.lib
W=/tmp/equiv_routed; mkdir -p "$W"

# $1 tag, $2 top, $3 gold RTL read line, $4 netlist path, $5 extra gate read (SRAM model or "")
prove_routed() {
  local tag="$1" top="$2" goldrtl="$3" nl="$4" extra="$5"
  cat > "$W/$tag.ys" <<EOF
$goldrtl
hierarchy -top $top -check
prep -top $top -flatten
design -save gold
design -reset
read_liberty -ignore_miss_func $LIB
$extra
read_verilog $nl
hierarchy -top $top
delete t:sg13cmos5l_fill_* t:sg13cmos5l_decap_* t:sg13cmos5l_antenna*
proc; memory; opt
flatten
opt_clean
design -stash gate
design -copy-from gold -as gold $top
design -copy-from gate -as gate $top
miter -equiv -flatten -make_assert gold gate miter
hierarchy -top miter
proc
flatten
async2sync
memory_map
opt -full
techmap
setundef -zero -init
dfflegalize -cell \$_DFF_P_ 0
simplemap
abc -g AND
write_aiger $W/$tag.aig
EOF
  "$YS" "$W/$tag.ys" > "$W/$tag.yslog" 2>&1 || { echo "[$tag] yosys FAILED (see $W/$tag.yslog)"; return 1; }
  echo "[$tag] miter: $("$ABC" -c "read $W/$tag.aig; print_stats" 2>&1 | tail -1 | sed 's/^.*: //')"
  "$ABC" -c "read $W/$tag.aig; dprove" 2>&1 | grep -iE "Networks are equivalent|NOT equivalent|counter-example" | tail -2
}

echo "=== (A) all-flop four-thread transceiver: RTL == ROUTED netlist ==="
prove_routed flop tt_um_barsat_pe_chip_mt_hs_rx \
  "read_verilog -sv src/pe_soc_mt_hs_rx.v src/sequencer.v src/pifo_headsort_rx.v src/prog_mem_flop.v" \
  runs/wokwi_flop_backup/final/nl/tt_um_barsat_pe_chip_mt_hs_rx.nl.v ""

echo ""
echo "=== (B) PRIMARY SUBMISSION (bm, SRAM-backed): RTL == ROUTED netlist (SRAM modelled both sides) ==="
prove_routed bm tt_um_barsat_pe_chip_mt_hs_rx_bm \
  "read_verilog -sv rtl/sram256_behav_sim.v src/pe_soc_mt_hs_rx_bigmem.v src/sequencer_bm.v src/pifo_headsort_rx.v src/prog_mem_flop.v" \
  runs/wokwi/final/nl/tt_um_barsat_pe_chip_mt_hs_rx_bm.nl.v \
  "read_verilog -sv rtl/sram256_behav_sim.v"
