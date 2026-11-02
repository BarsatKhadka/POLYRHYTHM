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
mutate_and_test 's/ak <=: bk/ak >=: bk/'                                              "min-select picks MAX instead of MIN"
mutate_and_test 's/let this = ~: (valid.(i).value) in/let this = (valid.(i).value) in/' "free-slot test inverted"
mutate_and_test 's/if_ (pop &: head_valid_r.value &: (head_idx_r.value ==:. i))/if_ (pop \&: head_valid_r.value)/' "pop clears regardless of head index"
mutate_and_test 's/let eff_valid i = valid.(i).value &: (~: (pop &: head_valid_r.value &: (head_idx_r.value ==:. i)))/let eff_valid i = valid.(i).value/' "pipeline: popped slot NOT masked from tree (stale-head double-fire)"
mutate_and_test 's/mux2 a_wins av bv/mux2 a_wins bv av/'                              "min-select valid flag swapped"
echo "mutation score: $killed/$total killed"
[ "$killed" = "$total" ] && echo "E16: all mutants killed -- the differential is adequate." || { echo "E16: a mutant SURVIVED -- investigate."; exit 1; }
