#!/usr/bin/env bash
# =============================================================================
# reproduce.sh -- the ONE command (checklist I2).
#
#   ./reproduce.sh            # or: bash reproduce.sh
#
# This is the single advertised entrypoint for reproducing PE-Chip's core,
# EDA-free evidence: the OCaml model/differential tests, the per-example
# compile==interp obligation (E10), the z3 formal proofs, and the third-party
# sigrok protocol-decoder oracles (E12). It delegates to tools/repro.sh and
# wraps it with a wall-clock timing summary, because checklist I2 asks the
# runner to "report the time".
#
# Pinned, reproducible environments (every tool version pinned):
#   * Docker:  docker build -t pe-chip . && docker run --rm pe-chip
#   * Nix:     nix develop  (then ./reproduce.sh)
# See docs/reproduce.md for the full pinned-version table and the honest scope
# split (this core suite vs the heavier RTL->GDS / LibreLane layer).
#
# What this does NOT run: the slow LibreLane/yosys/OpenSTA RTL->GDS flow and the
# Verilated host driver. Those need `source local-flow/env.sh` (or
# `nix develop .#eda`); the follow-on commands are printed at the end and
# documented in docs/reproduce.md as the heavy layer.
# =============================================================================
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
cd "$ROOT" || exit 1

START=$(date +%s)
printf '============================================================\n'
printf 'PE-Chip / TEMPO -- one-command reproduction (core suite)\n'
printf 'started: %s\n' "$(date '+%Y-%m-%d %H:%M:%S %Z')"
printf '============================================================\n'

bash "$ROOT/tools/repro.sh"
RC=$?

END=$(date +%s)
ELAPSED=$((END - START))
printf '\n============================================================\n'
printf 'TIMING: core reproduction wall-clock = %dm %ds (%ds total)\n' \
  "$((ELAPSED / 60))" "$((ELAPSED % 60))" "$ELAPSED"
if [ "$RC" -eq 0 ]; then
  printf 'RESULT: core suite PASSED (exit 0)\n'
else
  printf 'RESULT: core suite FAILED (exit %d)\n' "$RC"
fi
printf 'Heavy RTL->GDS layer (not run here): see docs/reproduce.md ->\n'
printf '  source local-flow/env.sh   # or: nix develop .#eda\n'
printf '  python tt/tt_tool.py --harden --ihp --no-docker   # RTL -> GDS\n'
printf '============================================================\n'
exit "$RC"
