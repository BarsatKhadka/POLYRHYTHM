#!/usr/bin/env bash
# sweep.sh -- E16 broad RTL mutation sweep for PE-Chip.
#
# Mutates the three RTL modules of the whole chip and scores how many mutants the
# existing verification suite KILLS. Families injected (see mutate.py): operator
# flips (+/-, &/|, ==/<>, </<=), constant perturbations, dropped assignments, and
# off-by-one on indices/widths.
#
# TARGETS and mechanism (the repo tree is NEVER left modified):
#   * lib/seq/seq.ml   (sequencer, Hardcaml)  -- mutate a /tmp copy, swap it in,
#   * rtl/pifo.ml      (PIFO, Hardcaml)           REGENERATE the Verilog to /tmp,
#                                                  restore the repo file at once.
#   * src/pe_soc.v     (integration, hand-written Verilog) -- mutate a /tmp copy.
# A global trap restores both .ml files from a pristine backup on ANY exit, and
# the /tmp work dir is removed. This is the sanctioned regenerate-via-trap pattern
# (cf. formal/pifo_mutation.sh), so src/lib/rtl are unchanged after the run.
#
# ORACLE basket (all confirmed PASS on pristine source before the sweep):
#   * formal/pifo_diff_tb.v            -- 20k-op PIFO differential vs an independent model
#   * rtl/pe_soc_{a3,setm,wrap,a11,a13,bridge,e19,reprog}_tb.v -- whole-chip RTL TBs
#   * rtl/pe_soc_mt_tb.v               -- the A8 multi-thread chip (seq + pifo)
# A mutant is KILLED if ANY oracle changes verdict (PASS->FAIL / compile error /
# crash / timeout), or if a Hardcaml mutant fails to regenerate (build rejects it).
#
#   cd /Users/barsat/PE-Chip && source local-flow/env.sh
#   export PATH=/Users/barsat/PE-Chip/_opam/bin:$PATH
#   bash formal/mutation_sweep/sweep.sh
set -u
ROOT=/Users/barsat/PE-Chip
MS=$ROOT/formal/mutation_sweep
MUT=$MS/mutate.py
RESULT=$MS/results.tsv
PY=$(command -v python3)
IVERILOG=$(command -v iverilog); VVP=$(command -v vvp)
[ -x "$IVERILOG" ] || { echo "iverilog not found -- source local-flow/env.sh"; exit 1; }
cd "$ROOT" || exit 1

WORK=$(mktemp -d /tmp/msweep.XXXXXX)
SEQ_ML=lib/seq/seq.ml
PIFO_ML=rtl/pifo.ml
cp "$SEQ_ML"  "$WORK/seq.ml.bak"
cp "$PIFO_ML" "$WORK/pifo.ml.bak"
restore_repo() { cp "$WORK/seq.ml.bak" "$SEQ_ML"; cp "$WORK/pifo.ml.bak" "$PIFO_ML"; }
trap 'restore_repo; rm -rf "$WORK"' EXIT

cp "$ROOT/src/pifo.v" "$ROOT/src/sequencer.v" "$ROOT/src/pe_soc.v" \
   "$ROOT/src/pe_soc_mt.v" "$ROOT/src/prog_mem_flop.v" "$WORK/"
PM="$WORK/prog_mem_flop.v"
: > "$RESULT"

TO=90
run_to() {
  "$@" & local pid=$!
  ( sleep "$TO"; kill -9 "$pid" 2>/dev/null ) & local wd=$!
  wait "$pid" 2>/dev/null; local rc=$?
  kill -9 "$wd" 2>/dev/null; wait "$wd" 2>/dev/null
  [ "$rc" -ge 128 ] && return 124
  return "$rc"
}

CHIP_TBS="pe_soc_a3_tb.v pe_soc_setm_tb.v pe_soc_wrap_tb.v pe_soc_a11_tb.v \
          pe_soc_a13_tb.v pe_soc_bridge_tb.v pe_soc_e19_tb.v pe_soc_reprog_tb.v"

oracle_pifodiff() { # <pifo.v>
  rm -f "$WORK/o.vvp" "$WORK/o.out"
  "$IVERILOG" -g2012 -o "$WORK/o.vvp" "$ROOT/formal/pifo_diff_tb.v" "$1" 2>"$WORK/o.cerr" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o.out" 2>&1 || return 1
  grep -q "PIFO-DIFF PASS" "$WORK/o.out"
}
oracle_chip() { # <tb> <pifo> <seq> <soc>
  rm -f "$WORK/o.vvp" "$WORK/o.out"
  "$IVERILOG" -g2012 -DSIM -o "$WORK/o.vvp" "$ROOT/rtl/$1" "$3" "$2" "$4" "$PM" 2>"$WORK/o.cerr" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o.out" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o.out"
}
oracle_mt() { # <pifo> <seq>
  rm -f "$WORK/o.vvp" "$WORK/o.out"
  "$IVERILOG" -g2012 -DSIM -o "$WORK/o.vvp" "$ROOT/rtl/pe_soc_mt_tb.v" "$WORK/pe_soc_mt.v" "$2" "$1" "$PM" 2>"$WORK/o.cerr" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o.out" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o.out"
}
# targeted sequencer-feature oracle (MSB-first SHIFT / counter-1 / BRPIN / WAITPIN)
oracle_feat() { # <pifo> <seq> <soc>
  rm -f "$WORK/o.vvp" "$WORK/o.out"
  "$IVERILOG" -g2012 -DSIM -o "$WORK/o.vvp" "$MS/seq_features_tb.v" "$2" "$1" "$3" "$PM" 2>"$WORK/o.cerr" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o.out" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o.out"
}
# targeted whole-chip oracle (exact telemetry high-water + RX-FIFO overflow boundary)
oracle_extra() { # <pifo> <seq> <soc>
  rm -f "$WORK/o.vvp" "$WORK/o.out"
  "$IVERILOG" -g2012 -DSIM -o "$WORK/o.vvp" "$MS/soc_extra_tb.v" "$2" "$1" "$3" "$PM" 2>"$WORK/o.cerr" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o.out" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o.out"
}

# run the oracle basket. echoes the killing oracle name or "SURVIVED".
run_basket() { # <tag> <pifo> <seq> <soc>
  local tag=$1 pifo=$2 seq=$3 soc=$4 tb
  if [ "$tag" = pifo ]; then oracle_pifodiff "$pifo" || { echo pifo_diff; return; }; fi
  for tb in $CHIP_TBS; do oracle_chip "$tb" "$pifo" "$seq" "$soc" || { echo "${tb%.v}"; return; }; done
  oracle_feat "$pifo" "$seq" "$soc" || { echo seq_features; return; }
  oracle_extra "$pifo" "$seq" "$soc" || { echo soc_extra; return; }
  if [ "$tag" = pifo ] || [ "$tag" = seq ]; then oracle_mt "$pifo" "$seq" || { echo mt; return; }; fi
  echo SURVIVED
}

echo "=== E16 mutation sweep (Hardcaml regen for seq+pifo, direct Verilog for pe_soc) ==="
echo "pristine baseline check..."
b1=$(run_basket soc  "$WORK/pifo.v" "$WORK/sequencer.v" "$WORK/pe_soc.v")
b2=$(run_basket pifo "$WORK/pifo.v" "$WORK/sequencer.v" "$WORK/pe_soc.v")
b3=$(run_basket seq  "$WORK/pifo.v" "$WORK/sequencer.v" "$WORK/pe_soc.v")
if [ "$b1" = SURVIVED ] && [ "$b2" = SURVIVED ] && [ "$b3" = SURVIVED ]; then
  echo "  baseline PASS (all oracles green on pristine source)"
else
  echo "  BASELINE FAILED (soc=$b1 pifo=$b2 seq=$b3) -- aborting"; exit 1
fi

killed=0; total=0

record() { # <tag> <id> <fam> <verdict> <killer> <desc>
  total=$((total+1))
  if [ "$4" = SURVIVED ]; then
    printf '%s\t%s\t%s\tSURVIVED\t%s\t%s\n' "$1" "$2" "$3" "-" "$6" >> "$RESULT"
    echo "  [SURVIVED] $1#$2 $3  $6"
  else
    killed=$((killed+1))
    printf '%s\t%s\t%s\tKILLED\t%s\t%s\n' "$1" "$2" "$3" "$5" "$6" >> "$RESULT"
    echo "  [KILLED by $5] $1#$2 $3  $6"
  fi
}

# ---- Hardcaml target: mutate .ml copy, swap in, regenerate Verilog, restore ----
sweep_ml() { # <tag: seq|pifo> <repo.ml> <exe> <bak>
  local tag=$1 mlfile=$2 exe=$3 bak=$4 cat n
  cat=$("$PY" -I "$MUT" mlcatalog "$mlfile")
  n=$(printf '%s\n' "$cat" | grep -c .)
  echo ""; echo "--- $tag ($mlfile, Hardcaml regen): $n mutants ---"
  local id fam lineno desc mlmut genv pifo seq soc verdict
  while IFS=$'\t' read -r id fam lineno desc; do
    [ -z "$id" ] && continue
    mlmut="$WORK/mut.ml"; genv="$WORK/gen_${tag}.v"
    "$PY" -I "$MUT" mlapply "$mlfile" "$id" "$mlmut" 2>"$WORK/apply.err" || { echo "  [SKIP] $tag#$id apply err"; continue; }
    cp "$mlmut" "$mlfile"
    if dune exec "$exe" -- --verilog > "$genv" 2>"$WORK/regen.err"; then
      cp "$bak" "$mlfile"                      # restore immediately after regen
      pifo="$WORK/pifo.v"; seq="$WORK/sequencer.v"; soc="$WORK/pe_soc.v"
      case "$tag" in pifo) pifo="$genv";; seq) seq="$genv";; esac
      verdict=$(run_basket "$tag" "$pifo" "$seq" "$soc")
      if [ "$verdict" = SURVIVED ]; then record "$tag" "$id" "$fam" SURVIVED "-" "$desc"
      else record "$tag" "$id" "$fam" KILLED "$verdict" "$desc"; fi
    else
      cp "$bak" "$mlfile"                      # restore even on regen failure
      record "$tag" "$id" "$fam" KILLED "regen-reject" "$desc"
    fi
  done <<EOF
$cat
EOF
}

# ---- Verilog target: mutate /tmp copy of pe_soc.v, no repo touch ----
sweep_v() { # <tag> <repo.v>
  local tag=$1 src=$2 cat n
  cat=$("$PY" -I "$MUT" catalog "$src" "$tag")
  n=$(printf '%s\n' "$cat" | grep -c .)
  echo ""; echo "--- $tag ($src, direct Verilog): $n mutants ---"
  local id fam lineno desc mfile verdict
  while IFS=$'\t' read -r id fam lineno desc; do
    [ -z "$id" ] && continue
    mfile="$WORK/mut_${tag}.v"
    "$PY" -I "$MUT" apply "$src" "$tag" "$id" "$mfile" 2>"$WORK/apply.err" || { echo "  [SKIP] $tag#$id apply err"; continue; }
    verdict=$(run_basket "$tag" "$WORK/pifo.v" "$WORK/sequencer.v" "$mfile")
    if [ "$verdict" = SURVIVED ]; then record "$tag" "$id" "$fam" SURVIVED "-" "$desc"
    else record "$tag" "$id" "$fam" KILLED "$verdict" "$desc"; fi
  done <<EOF
$cat
EOF
}

sweep_ml  seq  "$SEQ_ML"  ./rtl/sequencer.exe "$WORK/seq.ml.bak"
sweep_ml  pifo "$PIFO_ML" ./rtl/pifo.exe      "$WORK/pifo.ml.bak"
sweep_v   soc  "$ROOT/src/pe_soc.v"

echo ""
echo "================= MUTATION SCORE ================="
pct=$(awk "BEGIN{if($total>0) printf \"%.1f\", 100*$killed/$total; else print 0}")
echo "killed/total = $killed/$total  (${pct}%)"
echo ""; echo "per-module:"
awk -F'\t' '{m[$1]++; if($4=="KILLED") d[$1]++} END{for(x in m) printf "  %-5s %d/%d\n",x,d[x]+0,m[x]}' "$RESULT" | sort
echo ""; echo "per-family:"
awk -F'\t' '{k[$3]++; if($4=="KILLED") d[$3]++} END{for(f in k) printf "  %-14s %d/%d\n",f,d[f]+0,k[f]}' "$RESULT" | sort
echo ""; echo "survivors:"
awk -F'\t' '$4=="SURVIVED"{printf "  %s#%s %s %s\n",$1,$2,$3,$6}' "$RESULT"
echo ""; echo "full table -> $RESULT"
