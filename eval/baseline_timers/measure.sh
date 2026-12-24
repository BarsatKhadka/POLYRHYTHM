#!/usr/bin/env bash
# Matched scheduler-fabric area: shared appointment PIFO vs per-thread timer bank.
set -uo pipefail
LIB="/Users/barsat/pdk-ihp/ihp-sg13g2/libs.ref/sg13g2_stdcell/lib/sg13g2_stdcell_typ_1p20V_25C.lib"
command -v yosys >/dev/null || { echo "source local-flow/env.sh first"; exit 1; }
synth(){ yosys -p "read_verilog $1; synth -top $2 -flatten; dfflibmap -liberty $LIB; abc -liberty $LIB; stat -liberty $LIB" 2>&1 | grep "Chip area for module"; }
echo "shared PIFO (TEMPO):"; synth src/pifo.v pifo
echo "per-thread timers  :"; synth eval/baseline_timers/timer_bank.v timer_bank
