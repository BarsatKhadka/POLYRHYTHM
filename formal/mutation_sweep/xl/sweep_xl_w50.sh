#!/usr/bin/env bash
# sweep_xl_w50.sh -- ADDITIVE mutation sweep of the 50-WORD four-thread submission
#   src/pe_soc_mt_hs_bigmem.v  (module tt_um_barsat_pe_chip_mt_hs_bigmem, AW=6/WORDS=50)
#
# Additive to sweep_xl_mt.sh / sweep_xl.sh: it re-uses mutate_xl.py UNCHANGED (identical
# mutation catalog + classification method), so the mutant families/caps match the
# 32-word sweep exactly. The subject is the GROWN-MEMORY SoC; the kill oracle basket is
# the three bigmem testbenches that already sign off this module:
#   rtl/pe_soc_mt_hs_bigmem_cover_tb.v  (reset, per-thread ownership confinement,
#                                        high-index confinement, FOUR-THREAD ZERO-JITTER
#                                        exact-tick stream @51/61/71/81, beyond-word-31
#                                        reachability, sticky-late) -- standalone
#   rtl/pe_soc_mt_hs_bigmem_proto_tb.v  (thread0 UART-8N1 EMISSION scope-recovered;
#                                        PROG=loopback_rtl/uart_8n1_53, P=40, W0=1)
#   rtl/pe_soc_mt_hs_bigmem_dshot_tb.v  (thread0 DShot pulse-WIDTH EMISSION recovered;
#                                        PROG=dshot_loopback6/dshot7_55, NBITS=6)
#
# src/ is NEVER mutated in place: each mutant is written to a /tmp copy and compiled from
# there. Deps (sequencer.v, prog_mem_flop.v, pifo_headsort.v) are used pristine.
#
#   cd /Users/barsat/PE-Chip && source local-flow/env.sh
#   bash formal/mutation_sweep/xl/sweep_xl_w50.sh
set -u
ROOT=/Users/barsat/PE-Chip
XL=$ROOT/formal/mutation_sweep/xl
MUT=$XL/mutate_xl.py
RESULT=$XL/results_xl_w50.tsv
PY=$(command -v python3)
IVERILOG=$(command -v iverilog); VVP=$(command -v vvp)
[ -x "$IVERILOG" ] || { echo "iverilog not found -- source local-flow/env.sh"; exit 1; }
cd "$ROOT" || exit 1

WORK=$(mktemp -d /tmp/msweepw50.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
: > "$RESULT"

SEQ="$ROOT/src/sequencer.v"
PM="$ROOT/src/prog_mem_flop.v"
HS="$ROOT/eval/headsort/pifo_headsort.v"
BM="$ROOT/src/pe_soc_mt_hs_bigmem.v"

# proven pristine oracle invocations (see commit context / baseline run)
PROTO_FW="$ROOT/test/loopback_rtl/uart_8n1_53.hex"
PROTO_ARGS="+PROG=$PROTO_FW +NWORDS=36 +NSAMP=8 +P=40 +W0=1 +EXP=53"
DSHOT_FW="$ROOT/test/dshot_loopback6/dshot7_55.hex"
DSHOT_ARGS="+PROG=$DSHOT_FW +NWORDS=50 +NBITS=6 +THR=30 +EXP=55"

TO=180
run_to() {
  "$@" & local pid=$!
  ( sleep "$TO"; kill -9 "$pid" 2>/dev/null ) & local wd=$!
  wait "$pid" 2>/dev/null; local rc=$?
  kill -9 "$wd" 2>/dev/null; wait "$wd" 2>/dev/null
  [ "$rc" -ge 128 ] && return 124
  return "$rc"
}

# ---- oracles (return 0 if PASS; nonzero => mutant divergence => KILLED) ----
oracle_cover() { # <bmsoc>
  "$IVERILOG" -g2012 -DSIM -o "$WORK/o.vvp" "$ROOT/rtl/pe_soc_mt_hs_bigmem_cover_tb.v" "$1" "$SEQ" "$PM" "$HS" 2>"$WORK/ce" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o"
}
oracle_proto() { # <bmsoc>
  "$IVERILOG" -g2012 -DSIM -o "$WORK/o.vvp" "$ROOT/rtl/pe_soc_mt_hs_bigmem_proto_tb.v" "$1" "$SEQ" "$PM" "$HS" 2>"$WORK/ce" || return 1
  run_to "$VVP" "$WORK/o.vvp" $PROTO_ARGS >"$WORK/o" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o"
}
oracle_dshot() { # <bmsoc>
  "$IVERILOG" -g2012 -DSIM -o "$WORK/o.vvp" "$ROOT/rtl/pe_soc_mt_hs_bigmem_dshot_tb.v" "$1" "$SEQ" "$PM" "$HS" 2>"$WORK/ce" || return 1
  run_to "$VVP" "$WORK/o.vvp" $DSHOT_ARGS >"$WORK/o" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o"
}

# basket: KILLED if ANY oracle diverges. Echo killing oracle, or SURVIVED.
basket_bm() { oracle_cover "$1" || { echo cover; return; }
              oracle_proto "$1" || { echo proto; return; }
              oracle_dshot "$1" || { echo dshot; return; }; echo SURVIVED; }

echo "=== baseline (pristine must be all-green) ==="
b="$(basket_bm "$BM")"
[ "$b" = SURVIVED ] || { echo "BASELINE FAILED: killed by $b -- aborting"; exit 1; }
echo "  baseline PASS (cover + proto + dshot all green on pristine)"

tag=mthsbm
cat=$("$PY" -I "$MUT" catalog "$BM" "$tag")
echo ""; echo "--- $tag ($BM): $(printf '%s\n' "$cat" | grep -c .) mutants ---"
while IFS=$'\t' read -r id fam lineno desc; do
  [ -z "$id" ] && continue
  mfile="$WORK/mut_${tag}.v"
  "$PY" -I "$MUT" apply "$BM" "$tag" "$id" "$mfile" 2>"$WORK/ae" || { printf '%s\t%s\t%s\tKILLED\tapply-skip\t%s\n' "$tag" "$id" "$fam" "$desc" >> "$RESULT"; continue; }
  verdict=$(basket_bm "$mfile")
  if [ "$verdict" = SURVIVED ]; then
    printf '%s\t%s\t%s\tSURVIVED\t-\t%s\n' "$tag" "$id" "$fam" "$desc" >> "$RESULT"
    printf '  #%s %-14s SURVIVED  %s\n' "$id" "$fam" "$desc"
  else
    printf '%s\t%s\t%s\tKILLED\t%s\t%s\n' "$tag" "$id" "$fam" "$verdict" "$desc" >> "$RESULT"
    printf '  #%s %-14s KILLED(%s)\n' "$id" "$fam" "$verdict"
  fi
done <<EOF
$cat
EOF

echo ""
echo "================= 50-WORD (bigmem) MUTATION SCORE ================="
awk -F'\t' '{t++; if($4=="KILLED") k++}
  END{printf "  TOTAL %d/%d  (%.1f%%)\n",k,t,100*k/t}' "$RESULT"
echo ""; echo "survivors:"
awk -F'\t' '$4=="SURVIVED"{printf "  #%s %s %s\n",$2,$3,$6}' "$RESULT"
echo ""; echo "full table -> $RESULT"
