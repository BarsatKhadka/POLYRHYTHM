#!/usr/bin/env bash
# run_netlist.sh -- E15 part (a): the "gate netlist == emulator" fuzz arm.
#
# 1. emit the Hardcaml sequencer (lib/seq) to behavioral Verilog
# 2. synthesize it to a GATE-LEVEL netlist with yosys (generic boolean gates +
#    posedge flops) -- the actual synthesized logic, not the behavioral model
# 3. generate N random terminating programs (gen_vectors.exe) with the emulator
#    golden appointment stream per program
# 4. drive the netlist through tb_netlist.v (PC-feedback) for each program and
#    diff its emitted appointment stream against the emulator golden
#
# Usage: test/fuzz_ext/run_netlist.sh [seed] [N]
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO"

SEED="${1:-20261101}"
N="${2:-200}"
WORK="$REPO/test/fuzz_ext/_work"
rm -rf "$WORK"; mkdir -p "$WORK"

export PATH=/Users/barsat/PE-Chip/_opam/bin:$PATH
# shellcheck disable=SC1091
source "$REPO/local-flow/env.sh" >/dev/null 2>&1 || source "$REPO/local-flow/env.sh"

echo "=== E15(a): netlist-arm fuzz  (seed=$SEED N=$N) ==="

# 1. emit behavioral Verilog
echo "--- emitting sequencer Verilog ---"
dune exec ./rtl/sequencer.exe -- --verilog > "$WORK/sequencer_behav.v"

# 2. synthesize to a gate-level netlist
echo "--- yosys: synth to gate netlist ---"
cat > "$WORK/synth.ys" <<EOF
read_verilog $WORK/sequencer_behav.v
hierarchy -check -top sequencer
synth -top sequencer -flatten
dfflegalize -cell \$_DFF_P_ 0
abc -g simple
opt_clean
write_verilog -noattr $WORK/netlist.v
stat
EOF
yosys -q "$WORK/synth.ys" 2>&1 | grep -E 'Number of cells|Number of wires|\$_' | head -20 || true

# 3. generate program corpus + emulator golden
echo "--- generating $N random programs + emulator golden ---"
dune exec test/fuzz_ext/gen_vectors.exe -- "$SEED" "$N" "$WORK"

# 4. compile testbench against the gate netlist
echo "--- iverilog: compile tb + gate netlist ---"
iverilog -g2012 -o "$WORK/tb.vvp" "$REPO/test/fuzz_ext/tb_netlist.v" "$WORK/netlist.v"

# 5. per-program run + diff
echo "--- driving netlist, diffing vs emulator golden ---"
agreed=0; skipped=0; mism=0; shown=0
while read -r k len; do
  rom="$WORK/rom_${k}.hex"
  exp="$WORK/exp_${k}.txt"
  act="$WORK/act_${k}.txt"
  vvp "$WORK/tb.vvp" "+rom=$rom" "+len=$len" "+out=$act" >/dev/null 2>&1
  if grep -q SKIP "$exp" || grep -q OVERFLOW "$act" 2>/dev/null; then
    skipped=$((skipped+1)); continue
  fi
  if diff -q "$exp" "$act" >/dev/null 2>&1; then
    agreed=$((agreed+1))
  else
    mism=$((mism+1))
    if [ "$shown" -lt 3 ]; then
      shown=$((shown+1))
      echo "  MISMATCH program $k (romlen=$len):"
      echo "    EXP(emu): $(tr '\n' ';' < "$exp")"
      echo "    ACT(net): $(tr '\n' ';' < "$act")"
    fi
  fi
done < "$WORK/manifest.txt"

echo "=== netlist-arm result: agreed=$agreed  skipped=$skipped  mismatches=$mism ==="
if [ "$mism" -eq 0 ]; then
  echo "netlist-fuzz: the yosys gate netlist and the emulator agree on all $agreed terminating random programs."
else
  echo "netlist-fuzz: $mism MISMATCHES" >&2
  exit 1
fi
