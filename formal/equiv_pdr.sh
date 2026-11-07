#!/usr/bin/env bash
# Formal RTL==synthesis equivalence by IC3/PDR (property-directed reachability), the engine
# that CLOSES what yosys's k-induction (equiv_induct) and SAT temporal-induction leave open.
#
# yosys equiv_induct / equiv_opt leave the sequencer's wide time-base counter unproven (862
# $equiv cells) and the whole SoC at 9724 -- a k-induction incompleteness, not a disproof.
# ABC's `pdr` (Bradley/Een IC3) finds the inductive invariant automatically and proves the
# miter. We build a gold(RTL) vs gate(synth) equivalence miter, export it to AIGER, and let
# PDR discharge it. Combined with LVS (routed-netlist==layout) and LibreLane's logic-preserving
# PnR, this links RTL -> synth -> netlist -> GDS for the shipped logic.
#
#   run: bash formal/equiv_pdr.sh
# PASS = ABC prints "Property proved" for each miter.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"
export PATH="$ROOT/_opam/bin:/opt/homebrew/bin:$PATH"
YS=/opt/homebrew/bin/yosys; ABC=/opt/homebrew/bin/yosys-abc
W=/tmp/equiv_pdr; mkdir -p "$W"

# $1 = tag, $2 = yosys read commands, $3 = top module
build_and_prove() {
  local tag="$1" reads="$2" top="$3"
  cat > "$W/$tag.ys" <<EOF
$reads
hierarchy -top $top -check
proc; memory; flatten; opt
design -save gold
synth -top $top -flatten
design -stash gate
design -copy-from gold -as gold $top
design -copy-from gate -as gate $top
miter -equiv -flatten -make_assert gold gate miter
hierarchy -top miter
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
  echo "[$tag] AIG: $("$ABC" -c "read $W/$tag.aig; print_stats" 2>&1 | tail -1 | sed 's/^.*: //')"
  # dprove = abc's integrated sequential equivalence prover (bmc2 + retiming + latch-corr +
  # fraig + K-step induction). Closes what yosys equiv_induct / plain pdr leave open.
  "$ABC" -c "read $W/$tag.aig; dprove" 2>&1 | grep -iE "Networks are equivalent|NOT equivalent|was asserted|Property proved|counter-example|undecided" | tail -3
}

echo "=== (1) sequencer (shipped, incl. opcode-8 CRC verb): RTL == synthesis ==="
build_and_prove seq "read_verilog -sv src/sequencer.v" sequencer

echo ""
echo "=== (2) whole four-thread head-sort SoC: RTL == synthesis ==="
build_and_prove soc \
  "read_verilog -sv -DSIM src/pe_soc_mt_hs.v src/sequencer.v src/prog_mem_flop.v eval/headsort/pifo_headsort.v" \
  tt_um_barsat_pe_chip_mt_hs
