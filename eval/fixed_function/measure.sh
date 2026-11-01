#!/usr/bin/env bash
# =============================================================================
# measure.sh  --  G2 "cost of flexibility": synthesize each fixed-function
# single-protocol core in the SAME yosys + IHP sg13g2 flow PE-Chip uses, read
# the "Chip area for module" line, and print each area plus the SUM.
#
# Usage:   source /Users/barsat/PE-Chip/local-flow/env.sh   # once, for yosys
#          ./measure.sh
#
# Flow (identical to the one used for PE-Chip's own numbers):
#   read_verilog -sv <file>
#   synth -top <top> -flatten
#   dfflibmap -liberty <lib>
#   abc -liberty <lib>
#   stat -liberty <lib>
# =============================================================================
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="/Users/barsat/pdk-ihp/ihp-sg13g2/libs.ref/sg13g2_stdcell/lib/sg13g2_stdcell_typ_1p20V_25C.lib"

if ! command -v yosys >/dev/null 2>&1; then
    echo "ERROR: yosys not on PATH. Run: source /Users/barsat/PE-Chip/local-flow/env.sh" >&2
    exit 1
fi
if [ ! -f "$LIB" ]; then
    echo "ERROR: liberty not found at $LIB" >&2
    exit 1
fi

# core <display-name> <top-module> <file>
CORES=(
    "UART (TX+RX)|uart|$HERE/uart.v"
    "SPI master|spi_master|$HERE/spi_master.v"
    "I2C master|i2c_master|$HERE/i2c_master.v"
)

synth_area() {   # $1=top  $2=file  -> echoes area in um^2
    local top="$1" file="$2"
    yosys -p "
        read_verilog -sv $file;
        synth -top $top -flatten;
        dfflibmap -liberty $LIB;
        abc -liberty $LIB;
        stat -liberty $LIB
    " 2>&1 | awk '/Chip area for module/ {a=$NF} END {printf "%.3f", a}'
}

printf '\n%-18s %16s\n' "core" "chip area (um^2)"
printf -- '-%.0s' {1..36}; printf '\n'

sum=0
for entry in "${CORES[@]}"; do
    IFS='|' read -r name top file <<< "$entry"
    area="$(synth_area "$top" "$file")"
    printf '%-18s %16s\n' "$name" "$area"
    # accumulate with awk (floating point)
    sum="$(awk -v s="$sum" -v a="$area" 'BEGIN{printf "%.6f", s+a}')"
done

printf -- '-%.0s' {1..36}; printf '\n'
printf '%-18s %16s\n' "SUM (3 cores)" "$(awk -v s="$sum" 'BEGIN{printf "%.3f", s}')"
printf '\n'
printf 'PE-Chip (whole chip, ~38 protocols, reprogrammable): ~222,000 um^2\n'
printf 'Fixed-function sum above: %s um^2 for 3 protocols, no reprogrammability.\n\n' \
    "$(awk -v s="$sum" 'BEGIN{printf "%.0f", s}')"
