#!/usr/bin/env bash
# sweep_xl.sh -- WHOLE-RTL mutation sweep at scale (E16-XL) for PE-Chip / TEMPO.
#
# Additive superset of formal/mutation_sweep/sweep.sh. Mutates EVERY shipped RTL
# module of the chip, one mutation site per mutant, and scores how many the
# verification suite KILLS -- then classifies every survivor (see classify.py /
# RESULTS.md). The repo tree is NEVER left modified (regenerate-via-trap).
#
#   cd /Users/barsat/PE-Chip && source local-flow/env.sh
#   export PATH=/Users/barsat/PE-Chip/_opam/bin:$PATH
#   bash formal/mutation_sweep/xl/sweep_xl.sh
#
# Targets (one mutation site per mutant):
#   Hardcaml (mutate /tmp copy of the .ml, regenerate Verilog, restore at once):
#     lib/seq/seq.ml (sequencer) · rtl/pifo.ml (PIFO) · rtl/pifo_ma.ml (multi-apply PIFO)
#   Hand-written Verilog (mutate /tmp copy directly, src/ untouched):
#     src/pe_soc.v · src/pe_soc_mt.v · src/pe_soc_mt_hs.v · src/pe_soc_mt_ma.v
#     src/pifo_headsort.v
#
# Oracle basket -- strongest oracle per module (mutant KILLED if ANY diverges:
# PASS->FAIL / compile error / crash / timeout / regen-reject):
#   pifo_diff_tb (20k-op PIFO differential) · the 8 whole-chip RTL TBs ·
#   seq_features_tb + soc_extra_tb (added by the base sweep) ·
#   pe_soc_mt_tb (A8 multi-thread) · pe_soc_mt_ma_tb (multi-apply zero-jitter) ·
#   pe_soc_mt_hs_tb + eval/headsort/pifo_headsort_tb (head-sort zero-jitter) ·
#   DShot pulse-width loopback (survivor-recheck oracle for pe_soc.v: heavy
#     TSTAMP/RX-FIFO capture).
set -u
ROOT=/Users/barsat/PE-Chip
XL=$ROOT/formal/mutation_sweep/xl
MUT=$XL/mutate_xl.py
BASE=$ROOT/formal/mutation_sweep
RESULT=$XL/results_xl.tsv
PY=$(command -v python3)
IVERILOG=$(command -v iverilog); VVP=$(command -v vvp)
[ -x "$IVERILOG" ] || { echo "iverilog not found -- source local-flow/env.sh"; exit 1; }
command -v dune >/dev/null || { echo "dune not found -- export PATH=_opam/bin:\$PATH"; exit 1; }
cd "$ROOT" || exit 1

WORK=$(mktemp -d /tmp/msweepxl.XXXXXX)
SEQ_ML=lib/seq/seq.ml
PIFO_ML=rtl/pifo.ml
PIFOMA_ML=rtl/pifo_ma.ml
cp "$SEQ_ML" "$WORK/seq.ml.bak"
cp "$PIFO_ML" "$WORK/pifo.ml.bak"
cp "$PIFOMA_ML" "$WORK/pifo_ma.ml.bak"
restore_repo() { cp "$WORK/seq.ml.bak" "$SEQ_ML"; cp "$WORK/pifo.ml.bak" "$PIFO_ML"; cp "$WORK/pifo_ma.ml.bak" "$PIFOMA_ML"; }
trap 'restore_repo; rm -rf "$WORK"' EXIT

# pristine (committed) Verilog for every non-target module
cp "$ROOT"/src/pifo.v "$ROOT"/src/pifo_ma.v "$ROOT"/src/sequencer.v \
   "$ROOT"/src/pe_soc.v "$ROOT"/src/pe_soc_mt.v "$ROOT"/src/pe_soc_mt_hs.v \
   "$ROOT"/src/pe_soc_mt_ma.v "$ROOT"/src/pifo_headsort.v \
   "$ROOT"/src/prog_mem_flop.v "$WORK/"
PM="$WORK/prog_mem_flop.v"
P_PIFO="$WORK/pifo.v"; P_PIFOMA="$WORK/pifo_ma.v"; P_SEQ="$WORK/sequencer.v"
P_SOC="$WORK/pe_soc.v"; P_MT="$WORK/pe_soc_mt.v"; P_MTHS="$WORK/pe_soc_mt_hs.v"
P_MTMA="$WORK/pe_soc_mt_ma.v"; P_HS="$WORK/pifo_headsort.v"
: > "$RESULT"

TO=70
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

oracle_pifodiff() { # <pifo>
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
oracle_feat() { # <pifo> <seq> <soc>
  rm -f "$WORK/o.vvp" "$WORK/o.out"
  "$IVERILOG" -g2012 -DSIM -o "$WORK/o.vvp" "$BASE/seq_features_tb.v" "$2" "$1" "$3" "$PM" 2>"$WORK/o.cerr" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o.out" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o.out"
}
oracle_extra() { # <pifo> <seq> <soc>
  rm -f "$WORK/o.vvp" "$WORK/o.out"
  "$IVERILOG" -g2012 -DSIM -o "$WORK/o.vvp" "$BASE/soc_extra_tb.v" "$2" "$1" "$3" "$PM" 2>"$WORK/o.cerr" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o.out" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o.out"
}
oracle_mt() { # <pifo> <seq> <mtsoc>
  rm -f "$WORK/o.vvp" "$WORK/o.out"
  "$IVERILOG" -g2012 -DSIM -o "$WORK/o.vvp" "$ROOT/rtl/pe_soc_mt_tb.v" "$3" "$2" "$1" "$PM" 2>"$WORK/o.cerr" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o.out" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o.out"
}
oracle_mtma() { # <pifoma> <seq> <mtmasoc>
  rm -f "$WORK/o.vvp" "$WORK/o.out"
  "$IVERILOG" -g2012 -DSIM -o "$WORK/o.vvp" "$ROOT/rtl/pe_soc_mt_ma_tb.v" "$3" "$2" "$1" "$PM" 2>"$WORK/o.cerr" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o.out" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o.out"
}
oracle_mths() { # <seq> <mthssoc> <headsort>
  rm -f "$WORK/o.vvp" "$WORK/o.out"
  "$IVERILOG" -g2012 -o "$WORK/o.vvp" "$ROOT/rtl/pe_soc_mt_hs_tb.v" "$2" "$1" "$PM" "$3" 2>"$WORK/o.cerr" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o.out" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o.out"
}
oracle_hsunit() { # <headsort>
  rm -f "$WORK/o.vvp" "$WORK/o.out"
  "$IVERILOG" -g2012 -o "$WORK/o.vvp" "$ROOT/eval/headsort/pifo_headsort_tb.v" "$1" 2>"$WORK/o.cerr" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o.out" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o.out"
}
# zero-jitter / zero-late oracle on pe_soc.v (closes the exact-fire-tick gap E16-XL
# found: committed single-thread SoC TBs never assert late==0 / exact tick).
oracle_jitter() { # <pifo> <seq> <soc>
  rm -f "$WORK/o.vvp" "$WORK/o.out"
  "$IVERILOG" -g2012 -DSIM -o "$WORK/o.vvp" "$XL/soc_jitter_tb.v" "$2" "$1" "$3" "$PM" 2>"$WORK/o.cerr" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o.out" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o.out"
}
# survivor-recheck oracle: DShot pulse-width loopback on pe_soc.v (heavy RX/TSTAMP)
oracle_dshot() { # <pifo> <seq> <soc>
  rm -f "$WORK/o.vvp" "$WORK/o.out"
  "$IVERILOG" -g2012 -DSIM -o "$WORK/o.vvp" "$ROOT/rtl/pe_soc_dshot_loopback_tb.v" "$3" "$2" "$1" "$PM" 2>"$WORK/o.cerr" || return 1
  local name nwords nbits w0 w1 exp
  while read name nwords nbits w0 w1 exp; do
    run_to "$VVP" "$WORK/o.vvp" +PROG=$ROOT/test/dshot_loopback/$name.hex +NWORDS=$nwords \
         +NBITS=$nbits +W0=$w0 +W1=$w1 +EXP=$exp >"$WORK/o.out" 2>&1 || return 1
    grep -q "TB_RESULT PASS" "$WORK/o.out" || return 1
  done < <(head -3 "$ROOT/test/dshot_loopback/manifest.txt")
  return 0
}

# basket: echo killing-oracle name, or SURVIVED. Fast/discriminating oracles first.
run_basket() { # <tag> <pifo> <pifoma> <seq> <soc> <mtsoc> <mtmasoc> <mthssoc> <headsort>
  local tag=$1 pifo=$2 pifoma=$3 seq=$4 soc=$5 mt=$6 mtma=$7 mths=$8 hs=$9 tb
  case "$tag" in
    pifo)
      oracle_pifodiff "$pifo" || { echo pifo_diff; return; }
      oracle_feat "$pifo" "$seq" "$soc" || { echo seq_features; return; }
      for tb in $CHIP_TBS; do oracle_chip "$tb" "$pifo" "$seq" "$soc" || { echo "${tb%.v}"; return; }; done
      oracle_extra "$pifo" "$seq" "$soc" || { echo soc_extra; return; }
      oracle_mt "$pifo" "$seq" "$mt" || { echo mt; return; } ;;
    seq)
      oracle_feat "$pifo" "$seq" "$soc" || { echo seq_features; return; }
      oracle_chip pe_soc_a3_tb.v "$pifo" "$seq" "$soc" || { echo pe_soc_a3_tb; return; }
      for tb in pe_soc_setm_tb.v pe_soc_wrap_tb.v pe_soc_a11_tb.v pe_soc_a13_tb.v pe_soc_bridge_tb.v pe_soc_e19_tb.v pe_soc_reprog_tb.v; do
        oracle_chip "$tb" "$pifo" "$seq" "$soc" || { echo "${tb%.v}"; return; }; done
      oracle_extra "$pifo" "$seq" "$soc" || { echo soc_extra; return; }
      oracle_mt "$pifo" "$seq" "$mt" || { echo mt; return; }
      oracle_mtma "$pifoma" "$seq" "$mtma" || { echo mt_ma; return; }
      oracle_mths "$seq" "$mths" "$hs" || { echo mt_hs; return; } ;;
    pifoma)
      oracle_mtma "$pifoma" "$seq" "$mtma" || { echo mt_ma; return; } ;;
    hs)
      oracle_hsunit "$hs" || { echo headsort_unit; return; }
      oracle_mths "$seq" "$mths" "$hs" || { echo mt_hs; return; } ;;
    soc)
      oracle_chip pe_soc_a3_tb.v "$pifo" "$seq" "$soc" || { echo pe_soc_a3_tb; return; }
      for tb in pe_soc_setm_tb.v pe_soc_wrap_tb.v pe_soc_a11_tb.v pe_soc_a13_tb.v pe_soc_bridge_tb.v pe_soc_e19_tb.v pe_soc_reprog_tb.v; do
        oracle_chip "$tb" "$pifo" "$seq" "$soc" || { echo "${tb%.v}"; return; }; done
      oracle_feat "$pifo" "$seq" "$soc" || { echo seq_features; return; }
      oracle_extra "$pifo" "$seq" "$soc" || { echo soc_extra; return; }
      oracle_jitter "$pifo" "$seq" "$soc" || { echo soc_jitter; return; }
      oracle_dshot "$pifo" "$seq" "$soc" || { echo dshot_loopback; return; } ;;
    mt)
      oracle_mt "$pifo" "$seq" "$soc" || { echo mt; return; } ;;   # soc arg carries mutant
    mtma)
      oracle_mtma "$pifoma" "$seq" "$soc" || { echo mt_ma; return; } ;;
    mths)
      oracle_mths "$seq" "$soc" "$hs" || { echo mt_hs; return; } ;;
  esac
  echo SURVIVED
}

echo "=== E16-XL whole-RTL mutation sweep ==="
echo "regenerating pristine Hardcaml netlists + baseline check..."
dune exec ./rtl/pifo.exe    -- --verilog > "$P_PIFO"   2>/dev/null || { echo "pifo regen FAIL"; exit 1; }
dune exec ./rtl/pifo_ma.exe -- --verilog > "$P_PIFOMA" 2>/dev/null || { echo "pifo_ma regen FAIL"; exit 1; }
dune exec ./rtl/sequencer.exe -- --verilog > "$P_SEQ"  2>/dev/null || { echo "seq regen FAIL"; exit 1; }

B=""
for t in soc pifo seq pifoma hs; do
  v=$(run_basket "$t" "$P_PIFO" "$P_PIFOMA" "$P_SEQ" "$P_SOC" "$P_MT" "$P_MTMA" "$P_MTHS" "$P_HS")
  echo "  baseline[$t]=$v"; [ "$v" = SURVIVED ] || B="$B $t:$v"
done
for t in mt mtma mths; do
  case $t in
    mt)   v=$(run_basket mt   "$P_PIFO" "$P_PIFOMA" "$P_SEQ" "$P_MT"   "" "" "" "")  ;;
    mtma) v=$(run_basket mtma "$P_PIFO" "$P_PIFOMA" "$P_SEQ" "$P_MTMA" "" "" "" "")  ;;
    mths) v=$(run_basket mths "$P_PIFO" "$P_PIFOMA" "$P_SEQ" "$P_MTHS" "" "" "" "$P_HS") ;;
  esac
  echo "  baseline[$t]=$v"; [ "$v" = SURVIVED ] || B="$B $t:$v"
done
[ -z "$B" ] || { echo "BASELINE FAILED:$B -- aborting"; exit 1; }
echo "  baseline PASS (all oracles green on pristine source)"

killed=0; total=0
record() { # <tag> <id> <fam> <verdict> <killer> <desc>
  total=$((total+1))
  if [ "$4" = SURVIVED ]; then
    printf '%s\t%s\t%s\tSURVIVED\t-\t%s\n' "$1" "$2" "$3" "$6" >> "$RESULT"
    echo "  [SURVIVED] $1#$2 $3  $6"
  else
    killed=$((killed+1))
    printf '%s\t%s\t%s\tKILLED\t%s\t%s\n' "$1" "$2" "$3" "$5" "$6" >> "$RESULT"
  fi
}

# ---- Hardcaml target: mutate .ml, regenerate Verilog, restore at once ----
sweep_ml() { # <tag> <mlfile> <exe> <bak>
  local tag=$1 mlfile=$2 exe=$3 bak=$4 cat n
  cat=$("$PY" -I "$MUT" mlcatalog "$mlfile")
  n=$(printf '%s\n' "$cat" | grep -c .)
  echo ""; echo "--- $tag ($mlfile, Hardcaml regen): $n mutants ---"
  local id fam lineno desc genv pifo pifoma seq verdict
  while IFS=$'\t' read -r id fam lineno desc; do
    [ -z "$id" ] && continue
    genv="$WORK/gen_${tag}.v"
    "$PY" -I "$MUT" mlapply "$mlfile" "$id" "$WORK/mut.ml" 2>"$WORK/apply.err" || { echo "  [SKIP] $tag#$id apply err"; continue; }
    cp "$WORK/mut.ml" "$mlfile"
    if dune exec "$exe" -- --verilog > "$genv" 2>"$WORK/regen.err"; then
      cp "$bak" "$mlfile"
      pifo="$P_PIFO"; pifoma="$P_PIFOMA"; seq="$P_SEQ"
      case "$tag" in pifo) pifo="$genv";; pifoma) pifoma="$genv";; seq) seq="$genv";; esac
      verdict=$(run_basket "$tag" "$pifo" "$pifoma" "$seq" "$P_SOC" "$P_MT" "$P_MTMA" "$P_MTHS" "$P_HS")
      record "$tag" "$id" "$fam" "$([ "$verdict" = SURVIVED ] && echo SURVIVED || echo K)" "$verdict" "$desc"
    else
      cp "$bak" "$mlfile"
      record "$tag" "$id" "$fam" K regen-reject "$desc"
    fi
  done <<EOF
$cat
EOF
}

# ---- Verilog target: mutate /tmp copy directly ----
sweep_v() { # <tag> <src> <basket-soc-slot: soc|mt|mtma|mths|hs>
  local tag=$1 src=$2 slot=$3 cat n
  cat=$("$PY" -I "$MUT" catalog "$src" "$tag")
  n=$(printf '%s\n' "$cat" | grep -c .)
  echo ""; echo "--- $tag ($src, direct Verilog): $n mutants ---"
  local id fam lineno desc mfile verdict
  while IFS=$'\t' read -r id fam lineno desc; do
    [ -z "$id" ] && continue
    mfile="$WORK/mut_${tag}.v"
    "$PY" -I "$MUT" apply "$src" "$tag" "$id" "$mfile" 2>"$WORK/apply.err" || { echo "  [SKIP] $tag#$id apply err"; continue; }
    case "$slot" in
      soc)  verdict=$(run_basket soc  "$P_PIFO" "$P_PIFOMA" "$P_SEQ" "$mfile" "$P_MT" "$P_MTMA" "$P_MTHS" "$P_HS") ;;
      mt)   verdict=$(run_basket mt   "$P_PIFO" "$P_PIFOMA" "$P_SEQ" "$mfile" "" "" "" "") ;;
      mtma) verdict=$(run_basket mtma "$P_PIFO" "$P_PIFOMA" "$P_SEQ" "$mfile" "" "" "" "") ;;
      mths) verdict=$(run_basket mths "$P_PIFO" "$P_PIFOMA" "$P_SEQ" "$mfile" "" "" "" "$P_HS") ;;
      hs)   verdict=$(run_basket hs   "$P_PIFO" "$P_PIFOMA" "$P_SEQ" "$P_SOC" "$P_MT" "$P_MTMA" "$P_MTHS" "$mfile") ;;
    esac
    record "$tag" "$id" "$fam" "$([ "$verdict" = SURVIVED ] && echo SURVIVED || echo K)" "$verdict" "$desc"
  done <<EOF
$cat
EOF
}

sweep_ml  seq    "$SEQ_ML"    ./rtl/sequencer.exe "$WORK/seq.ml.bak"
sweep_ml  pifo   "$PIFO_ML"   ./rtl/pifo.exe      "$WORK/pifo.ml.bak"
sweep_ml  pifoma "$PIFOMA_ML" ./rtl/pifo_ma.exe   "$WORK/pifo_ma.ml.bak"
sweep_v   soc    "$ROOT/src/pe_soc.v"         soc
sweep_v   mt     "$ROOT/src/pe_soc_mt.v"      mt
sweep_v   mtma   "$ROOT/src/pe_soc_mt_ma.v"   mtma
sweep_v   mths   "$ROOT/src/pe_soc_mt_hs.v"   mths
sweep_v   hs     "$ROOT/src/pifo_headsort.v"  hs

echo ""
echo "================= E16-XL MUTATION SCORE ================="
pct=$(awk "BEGIN{if($total>0) printf \"%.1f\", 100*$killed/$total; else print 0}")
echo "killed/total = $killed/$total  (${pct}% raw)"
echo ""; echo "per-module:"
awk -F'\t' '{m[$1]++; if($4=="KILLED") d[$1]++} END{for(x in m) printf "  %-7s %d/%d\n",x,d[x]+0,m[x]}' "$RESULT" | sort
echo ""; echo "per-family:"
awk -F'\t' '{k[$3]++; if($4=="KILLED") d[$3]++} END{for(f in k) printf "  %-16s %d/%d\n",f,d[f]+0,k[f]}' "$RESULT" | sort
echo ""; echo "survivors (classify each in RESULTS.md):"
awk -F'\t' '$4=="SURVIVED"{printf "  %s#%s %s %s\n",$1,$2,$3,$6}' "$RESULT"
echo ""; echo "full table -> $RESULT"
