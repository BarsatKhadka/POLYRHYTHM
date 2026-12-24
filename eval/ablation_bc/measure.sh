#!/usr/bin/env bash
set -uo pipefail
LIB="$PDK_ROOT/ihp-sg13g2/libs.ref/sg13g2_stdcell/lib/sg13g2_stdcell_typ_1p20V_25C.lib"
area(){ yosys -p "read_verilog -sv $1; synth -top $2 -flatten; dfflibmap -liberty $LIB; abc -liberty $LIB; stat -liberty $LIB" 2>&1 | grep "Chip area for module"; }
echo "A  shared16 single-fire :"; area src/pifo.v pifo
echo "C  head-sort multi-apply:"; area eval/headsort/pifo_headsort.v pifo_headsort
echo "B_nosort (C - sort)     :"; area eval/ablation_bc/pifo_B_nosort.v pifo_B_nosort
echo "B_shared (dynamic pool) :"; area eval/ablation_bc/pifo_B_shared.v pifo_B_shared
