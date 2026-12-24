#!/usr/bin/env bash
# run_proofcheck.sh -- end-to-end externally-PROOF-CHECKED UNSAT for the PIFO
# head-sort property  head_key == argmin{hkey[t] : hv[t]}  (and head_valid==|hv).
#
# Pipeline:  Verilog miter --(yosys)--> AIG --(abc)--> DIMACS CNF
#            --(cadical, DRAT-logging)--> UNSAT + DRAT proof
#            --(drat-trim)--> VERIFIED   (+ LRAT emitted for cake_lpr)
#
# UNSAT  <=>  the property holds.  The UNSAT is not merely trusted from the
# solver: drat-trim independently re-checks the resolution proof. A deliberately
# broken "mutant" miter is run too and MUST come back SAT, proving the check is
# not vacuous.
#
# Toolchain (built once into $PC, outside the repo -- untrusted-source hygiene):
#   drat-trim : github.com/marijnheule/drat-trim   (cc drat-trim.c -O2)
#   cadical   : github.com/arminbiere/cadical 3.0.1 (./configure && make)
# yosys 0.62 + yosys-abc come from `source local-flow/env.sh`.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PC="${PC:-/tmp/proofcheck_build}"
DRAT="$PC/drat-trim-bin"
CADICAL="$PC/cadical/build/cadical"

command -v yosys     >/dev/null || { echo "yosys not on PATH -- source local-flow/env.sh"; exit 1; }
command -v yosys-abc >/dev/null || { echo "yosys-abc not on PATH -- source local-flow/env.sh"; exit 1; }
[ -x "$DRAT" ]    || { echo "drat-trim not built at $DRAT"; exit 1; }
[ -x "$CADICAL" ] || { echo "cadical not built at $CADICAL";  exit 1; }

cd "$HERE"

build_cnf () { # <verilog> <top> <out.cnf>
  yosys -q -p "read_verilog -sv $1; hierarchy -top $2; proc; flatten; opt; techmap; opt; aigmap; write_aiger _t.aig"
  yosys-abc -q "read_aiger _t.aig; strash; write_cnf $3" >/dev/null
  rm -f _t.aig
}

echo "== 1. property miter -> CNF =="
build_cnf headmin_miter.v headmin_miter headmin.cnf

echo "== 2. solve with cadical (DRAT-logging) -- expect UNSAT =="
# cadical exits 20 on UNSAT, 10 on SAT -- both are "success" for us, so guard set -e
"$CADICAL" headmin.cnf headmin.drat --no-binary >cadical.log 2>&1 || true
grep -E '^s ' cadical.log

echo "== 3. INDEPENDENT proof-check with drat-trim (+ emit LRAT for cake_lpr) =="
"$DRAT" headmin.cnf headmin.drat -L headmin.lrat >drattrim.log 2>&1 || true
grep -aoE 's (VERIFIED|NOT VERIFIED)' drattrim.log   # -L mode prefixes verdict with \r

echo "== 4. anti-vacuity teeth: broken mutant MUST be SAT =="
build_cnf headmin_miter_MUTANT.v headmin_miter headmin_mut.cnf
"$CADICAL" headmin_mut.cnf >cadical_mut.log 2>&1 || true
grep -E '^s ' cadical_mut.log

echo
if grep -q '^s UNSATISFIABLE' cadical.log && grep -aq 's VERIFIED' drattrim.log \
   && grep -q '^s SATISFIABLE' cadical_mut.log; then
  echo "RESULT: property UNSAT, proof VERIFIED by drat-trim; mutant SAT (non-vacuous)."
else
  echo "RESULT: UNEXPECTED -- inspect *.log"; exit 1
fi
