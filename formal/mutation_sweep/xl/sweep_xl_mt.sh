#!/usr/bin/env bash
# sweep_xl_mt.sh -- SCOPED re-sweep of the FOUR-THREAD submission modules
#   src/pe_soc_mt.v (mt) · src/pe_soc_mt_hs.v (mths) · src/pifo_headsort.v (hs)
# with the ADDITIVE coverage testbenches folded into each module's oracle basket.
#
# This is additive to sweep_xl.sh: it re-uses mutate_xl.py (identical catalog, so the
# mutant IDs line up 1:1 with results_xl.tsv) but augments the basket with:
#   rtl/pe_soc_mt_cover_tb.v        (mt : ownership confinement, exact-tick stream,
#                                         per-thread + all-four reserved-quota, late flag)
#   rtl/pe_soc_mt_hs_cover_tb.v     (mths: ownership confinement, 4-thread zero-jitter
#                                         exact-tick stream forcing t2/t3, reset+late flag)
#   eval/headsort/pifo_headsort_distinct_tb.v (hs: distinct-key global-min telemetry)
# src/ is NEVER mutated in place: each mutant is written to a /tmp copy and compiled from
# there; the sequencer is regenerated pristine from lib/seq (not mutated in this scope).
#
#   cd /Users/barsat/PE-Chip && source local-flow/env.sh
#   export PATH=/Users/barsat/PE-Chip/_opam/bin:$PATH
#   bash formal/mutation_sweep/xl/sweep_xl_mt.sh
set -u
ROOT=/Users/barsat/PE-Chip
XL=$ROOT/formal/mutation_sweep/xl
MUT=$XL/mutate_xl.py
RESULT=$XL/results_xl_mt.tsv
PY=$(command -v python3)
IVERILOG=$(command -v iverilog); VVP=$(command -v vvp)
[ -x "$IVERILOG" ] || { echo "iverilog not found -- source local-flow/env.sh"; exit 1; }
command -v dune >/dev/null || { echo "dune not found -- export PATH=_opam/bin:\$PATH"; exit 1; }
cd "$ROOT" || exit 1

WORK=$(mktemp -d /tmp/msweepmt.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
: > "$RESULT"

echo "regenerating pristine sequencer netlist..."
dune exec ./rtl/sequencer.exe -- --verilog > "$WORK/sequencer.v" 2>/dev/null || { echo "seq regen FAIL"; exit 1; }
SEQ="$WORK/sequencer.v"
PM="$ROOT/src/prog_mem_flop.v"
PIFO="$ROOT/src/pifo.v"
P_MT="$ROOT/src/pe_soc_mt.v"; P_MTHS="$ROOT/src/pe_soc_mt_hs.v"; P_HS="$ROOT/src/pifo_headsort.v"

TO=120
run_to() {
  "$@" & local pid=$!
  ( sleep "$TO"; kill -9 "$pid" 2>/dev/null ) & local wd=$!
  wait "$pid" 2>/dev/null; local rc=$?
  kill -9 "$wd" 2>/dev/null; wait "$wd" 2>/dev/null
  [ "$rc" -ge 128 ] && return 124
  return "$rc"
}

# ---- oracles (return 0 if PASS; nonzero => mutant divergence => KILLED) ----
oracle_mt_old() { # <mtsoc>
  "$IVERILOG" -g2012 -DSIM -o "$WORK/o.vvp" "$ROOT/rtl/pe_soc_mt_tb.v" "$1" "$SEQ" "$PIFO" "$PM" 2>"$WORK/ce" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o"
}
oracle_mt_cover() { # <mtsoc>
  "$IVERILOG" -g2012 -DSIM -o "$WORK/o.vvp" "$ROOT/rtl/pe_soc_mt_cover_tb.v" "$1" "$SEQ" "$PIFO" "$PM" 2>"$WORK/ce" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o"
}
oracle_mths_old() { # <mthssoc> <headsort>
  "$IVERILOG" -g2012 -o "$WORK/o.vvp" "$ROOT/rtl/pe_soc_mt_hs_tb.v" "$1" "$SEQ" "$PM" "$2" 2>"$WORK/ce" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o"
}
oracle_mths_cover() { # <mthssoc> <headsort>
  "$IVERILOG" -g2012 -o "$WORK/o.vvp" "$ROOT/rtl/pe_soc_mt_hs_cover_tb.v" "$1" "$SEQ" "$PM" "$2" 2>"$WORK/ce" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o"
}
oracle_hs_unit() { # <headsort>
  "$IVERILOG" -g2012 -o "$WORK/o.vvp" "$ROOT/eval/headsort/pifo_headsort_tb.v" "$1" 2>"$WORK/ce" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o"
}
oracle_hs_distinct() { # <headsort>
  "$IVERILOG" -g2012 -o "$WORK/o.vvp" "$ROOT/eval/headsort/pifo_headsort_distinct_tb.v" "$1" 2>"$WORK/ce" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o"
}

# basket per module: KILLED if ANY oracle diverges. Echo killing oracle, or SURVIVED.
basket_mt()   { oracle_mt_old   "$1"      || { echo mt_tb;        return; }
                oracle_mt_cover "$1"      || { echo mt_cover;     return; }; echo SURVIVED; }
basket_mths() { oracle_mths_old   "$1" "$P_HS" || { echo mt_hs_tb;    return; }
                oracle_mths_cover "$1" "$P_HS" || { echo mt_hs_cover; return; }; echo SURVIVED; }
basket_hs()   { oracle_hs_unit     "$1"   || { echo hs_unit;      return; }
                oracle_hs_distinct "$1"   || { echo hs_distinct;  return; }
                oracle_mths_old "$P_MTHS" "$1" || { echo mt_hs_tb; return; }
                oracle_mths_cover "$P_MTHS" "$1" || { echo mt_hs_cover; return; }; echo SURVIVED; }

echo "=== baseline (pristine must be all-green) ==="
b=""
[ "$(basket_mt   "$P_MT")"   = SURVIVED ] || b="$b mt:$(basket_mt   "$P_MT")"
[ "$(basket_mths "$P_MTHS")" = SURVIVED ] || b="$b mths:$(basket_mths "$P_MTHS")"
[ "$(basket_hs   "$P_HS")"   = SURVIVED ] || b="$b hs:$(basket_hs   "$P_HS")"
[ -z "$b" ] || { echo "BASELINE FAILED:$b -- aborting"; exit 1; }
echo "  baseline PASS"

sweep_mod() { # <tag> <src> <basketfn>
  local tag=$1 src=$2 bfn=$3 cat id fam lineno desc mfile verdict
  cat=$("$PY" -I "$MUT" catalog "$src" "$tag")
  echo ""; echo "--- $tag ($src): $(printf '%s\n' "$cat" | grep -c .) mutants ---"
  while IFS=$'\t' read -r id fam lineno desc; do
    [ -z "$id" ] && continue
    mfile="$WORK/mut_${tag}.v"
    "$PY" -I "$MUT" apply "$src" "$tag" "$id" "$mfile" 2>"$WORK/ae" || { printf '%s\t%s\t%s\tKILLED\tapply-skip\t%s\n' "$tag" "$id" "$fam" "$desc" >> "$RESULT"; continue; }
    verdict=$("$bfn" "$mfile")
    if [ "$verdict" = SURVIVED ]; then
      printf '%s\t%s\t%s\tSURVIVED\t-\t%s\n' "$tag" "$id" "$fam" "$desc" >> "$RESULT"
    else
      printf '%s\t%s\t%s\tKILLED\t%s\t%s\n' "$tag" "$id" "$fam" "$verdict" "$desc" >> "$RESULT"
    fi
  done <<EOF
$cat
EOF
}

sweep_mod mt   "$P_MT"   basket_mt
sweep_mod mths "$P_MTHS" basket_mths
sweep_mod hs   "$P_HS"   basket_hs

echo ""
echo "================= SCOPED FOUR-THREAD MUTATION SCORE (augmented basket) ================="
awk -F'\t' '{m[$1]++; if($4=="KILLED") d[$1]++}
  END{t=0;k=0; for(x in m){printf "  %-6s %d/%d\n",x,d[x]+0,m[x]; t+=m[x]; k+=d[x]+0}
      printf "  %-6s %d/%d  (%.1f%%)\n","TOTAL",k,t,100*k/t}' "$RESULT" | sort
echo ""; echo "remaining survivors:"
awk -F'\t' '$4=="SURVIVED"{printf "  %s#%s %s %s\n",$1,$2,$3,$6}' "$RESULT"
echo ""; echo "full table -> $RESULT"
