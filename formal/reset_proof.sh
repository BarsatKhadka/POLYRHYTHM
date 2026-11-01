#!/usr/bin/env bash
# reset_proof.sh -- reset correctness on the GENERATED RTL (checklist A7 / E3).
# Proves, with yosys SAT, that asserting `clear` for one cycle forces the control
# state to its defined reset value FROM ANY INITIAL STATE (the flops power up with
# arbitrary values on CMOS5L, so this must hold for a fully symbolic start state).
# Method: unroll 2 timeframes, set clear=1 in frame 1, prove the reg == reset value
# in frame 2; the frame-1 state is unconstrained (= any state). "no model: SUCCESS"
# means there is no initial state that escapes the reset.
#
#   source local-flow/env.sh && bash formal/reset_proof.sh
#
# NOTE (honest scope): this covers the CONTROL/QUEUE state. The flop program memory
# (src/prog_mem_flop.v) has no reset -- it is X until written -- so the chip reaches
# a fully-defined state only after the host loads firmware (load-before-run is part
# of the operating protocol; see docs/execution_spec.md and rtl/pe_soc_reprog_tb.v).
set -e
root="$(cd "$(dirname "$0")/.." && pwd)"
prove () { # <file> <top> <signal> <value> <label>
  local out
  out=$(yosys -p "read_verilog $1; prep -top $2; sat -seq 2 -set-at 1 clear 1 -prove $3 $4 -prove-skip 1" 2>&1 || true)
  if echo "$out" | grep -q "no model found: SUCCESS"; then
    echo "  [PROVEN] $5"
  else
    echo "  [FAIL]   $5"; echo "$out" | tail -5; exit 1
  fi
}
echo "=== reset correctness on generated RTL (clear forces known state from any state) ==="
prove "$root/src/sequencer.v" sequencer pc        0 "sequencer: clear -> pc = 0"
prove "$root/src/sequencer.v" sequencer now       0 "sequencer: clear -> now = 0"
prove "$root/src/pifo.v"      pifo      any_valid 0 "pifo: clear -> any_valid = 0 (queue empty)"
prove "$root/src/pifo.v"      pifo      head_valid 0 "pifo: clear -> head_valid = 0"
# queue_inv (occupancy invariant model) if present
if [ -f /tmp/queue_inv.v ]; then
  prove /tmp/queue_inv.v queue_inv occ 0 "queue_inv: clear -> occ = 0"
fi
echo "reset: all control/queue state reaches its defined reset value from ANY initial state. SUCCESS"
