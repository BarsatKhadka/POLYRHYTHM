#!/usr/bin/env bash
# run_host.sh -- build the Verilated pin-level bridge and run the host scenario.
#   usage:  source local-flow/env.sh ; bash host/run_host.sh
# Reproducible, CI-style: one command, prints PASS/FAIL, exits non-zero on fail.
set -euo pipefail

# repo root = parent of this script's dir
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
cd "$ROOT"

OBJ="$HERE/obj_dir"
EXE="$OBJ/pe_bridge"

command -v verilator >/dev/null 2>&1 || {
    echo "verilator not on PATH -- run:  source local-flow/env.sh" >&2
    exit 2
}

echo "== building Verilated DUT + pin bridge =="
verilator --cc --exe --build -j 0 \
    --top-module tt_um_barsat_pe_chip \
    --Mdir "$OBJ" -o pe_bridge \
    -Wno-fatal +define+SIM \
    "$HERE/vbridge.cpp" \
    src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v

echo "== running host scenario =="
python3 "$HERE/scenario.py" "$EXE"
rc=$?
if [ "$rc" -eq 0 ]; then
    echo "HOST RESULT: PASS"
else
    echo "HOST RESULT: FAIL"
fi
exit "$rc"
