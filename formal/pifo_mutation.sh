#!/usr/bin/env bash
# pifo_mutation.sh -- RTL mutation testing (checklist E16) for the PIFO, using the
# differential (formal/pifo_diff_tb.v, which checks the RTL against an independent
# spec-first reference over 20,000 random ops) as the adequacy oracle. We inject a
# fault into the PIFO *design source* (rtl/pifo.ml), regenerate the Verilog to /tmp
# (src/pifo.v is never touched), run the differential, and require it to FAIL
# (mutant KILLED). A mutant that SURVIVES would mean the test is not discriminating.
#
#   export PATH=_opam/bin:$PATH; source local-flow/env.sh; bash formal/pifo_mutation.sh
set -e
root="$(cd "$(dirname "$0")/.." && pwd)"; cd "$root"
bak=$(mktemp); cp rtl/pifo.ml "$bak"
restore () { cp "$bak" rtl/pifo.ml; }
trap restore EXIT   # always restore the design, even on error
killed=0; total=0
mutate_and_test () { # <sed-expr> <label>
  total=$((total+1))
  cp "$bak" rtl/pifo.ml
  sed -i '' "$1" rtl/pifo.ml
  dune exec ./rtl/pifo.exe -- --verilog > /tmp/pifo_mut.v 2>/dev/null
  cp "$bak" rtl/pifo.ml
  iverilog -g2012 -o /tmp/pm.vvp formal/pifo_diff_tb.v /tmp/pifo_mut.v 2>/dev/null
  if vvp /tmp/pm.vvp 2>/dev/null | grep -q "PIFO-DIFF FAIL"; then
    echo "  [KILLED]   $2"; killed=$((killed+1))
  else
    echo "  [SURVIVED] $2"
  fi
}
echo "=== E16: PIFO RTL mutation testing (differential as oracle) ==="
# Sorted shift-register PIFO mutants (the differential is the oracle):
mutate_and_test 's/(sh key i) <=: ins_key/(sh key i) >=: ins_key/'                    "sort order reversed (insert position wrong -> not min-first)"
mutate_and_test 's/else mux2 pop (gv valid (i + 1)) (gv valid i)/else mux2 pop (gv valid i) (gv valid (i + 1))/' "pop shifts the wrong direction (does not remove the head)"
mutate_and_test 's/let free_found = ~: (gv valid (depth - 1)) in/let free_found = (gv valid (depth - 1)) in/' "free-found inverted"
mutate_and_test 's/output "head_key" (gv key 0)/output "head_key" (gv key 1)/'        "head reports the 2nd entry, not the min"
mutate_and_test 's/(~: (before i)) &: (before (i - 1))/(~: (before i))/'              "insert-position (at_pos) ignores the left-neighbor boundary"
echo "mutation score: $killed/$total killed"
[ "$killed" = "$total" ] && echo "E16: all mutants killed -- the differential is adequate." || { echo "E16: a mutant SURVIVED -- investigate."; exit 1; }
