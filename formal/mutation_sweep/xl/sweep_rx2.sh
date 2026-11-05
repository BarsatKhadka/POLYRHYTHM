#!/usr/bin/env bash
# sweep_rx.sh -- mutation sweep on the ASYNC-RECEIVE TRANSCEIVER SoC (TEMPO / PE-Chip).
#
# Additive superset of sweep_xl.sh, pointed at the two NEW transceiver modules:
#     src/pe_soc_mt_hs_rx.v    (tag rx   -- per-thread async-receive head-sort SoC)
#     src/pifo_headsort_rx.v   (tag hsrx -- head-sort PIFO with per-thread RX taps)
# One mutation site per mutant; src/ is NEVER modified (mutate a /tmp copy only).
#
#   cd /Users/barsat/PE-Chip && source local-flow/env.sh
#   export PATH=/Users/barsat/PE-Chip/_opam/bin:$PATH
#   bash formal/mutation_sweep/xl/sweep_rx.sh
#
# Oracle basket (mutant KILLED if ANY diverges: PASS->FAIL / compile error / crash /
# timeout). Fast/most-discriminating oracle first so kills short-circuit:
#     cover      rtl/pe_soc_mt_hs_rx_cover_tb.v      (ownership confinement + zero-jitter)
#     demo       rtl/pe_soc_mt_hs_rx_tb.v            (TSTAMP + SAMPLE/RXLD/echo + WAITPIN arbiter)
#     4t         rtl/pe_soc_mt_hs_rx_4t_tb.v         (4-thread concurrent receive/echo)
#     isolation  rtl/pe_soc_mt_hs_rx_isolation_tb.v  (per-thread reactive isolation, bit-identical)
#     proto      rtl/pe_soc_mt_hs_rx_proto_tb.v      (two threads decode real UART + clocked bytes)
set -u
ROOT=/Users/barsat/PE-Chip
XL=$ROOT/formal/mutation_sweep/xl
MUT=$XL/mutate_xl.py
RESULT=$XL/results_rx2.tsv
PY=$(command -v python3)
IVERILOG=$(command -v iverilog); VVP=$(command -v vvp)
[ -x "$IVERILOG" ] || { echo "iverilog not found -- source local-flow/env.sh"; exit 1; }
cd "$ROOT" || exit 1

WORK=$(mktemp -d /tmp/msweeprx.XXXXXX)
trap 'rm -rf "$WORK"' EXIT

# pristine (committed) copies of every NON-target dependency
cp "$ROOT/src/sequencer.v" "$ROOT/src/prog_mem_flop.v" \
   "$ROOT/src/pe_soc_mt_hs_rx.v" "$ROOT/src/pifo_headsort_rx.v" "$WORK/"
PM="$WORK/prog_mem_flop.v"; SEQ="$WORK/sequencer.v"
P_RX="$WORK/pe_soc_mt_hs_rx.v"; P_HSRX="$WORK/pifo_headsort_rx.v"
: > "$RESULT"

TO=150
run_to() {
  "$@" & local pid=$!
  ( sleep "$TO"; kill -9 "$pid" 2>/dev/null ) & local wd=$!
  wait "$pid" 2>/dev/null; local rc=$?
  kill -9 "$wd" 2>/dev/null; wait "$wd" 2>/dev/null
  [ "$rc" -ge 128 ] && return 124
  return "$rc"
}

# one oracle TB: compile {tb, soc, seq, pm, hs} and require TB_RESULT PASS
oracle() { # <tb> <soc> <hs>
  rm -f "$WORK/o.vvp" "$WORK/o.out"
  "$IVERILOG" -g2012 -o "$WORK/o.vvp" "$ROOT/rtl/$1" "$2" "$SEQ" "$PM" "$3" 2>"$WORK/o.cerr" || return 1
  run_to "$VVP" "$WORK/o.vvp" >"$WORK/o.out" 2>&1 || return 1
  grep -q "TB_RESULT PASS" "$WORK/o.out"
}

# basket: echo killing-oracle name, or SURVIVED. <soc> <hs> carry the mutant-or-pristine.
run_basket() { # <soc> <hs>
  local soc=$1 hs=$2
  oracle pe_soc_mt_hs_rx_cover_tb.v     "$soc" "$hs" || { echo cover;     return; }
  oracle pe_soc_mt_hs_rx_tb.v           "$soc" "$hs" || { echo demo;      return; }
  oracle pe_soc_mt_hs_rx_4t_tb.v        "$soc" "$hs" || { echo 4t;        return; }
  oracle pe_soc_mt_hs_rx_isolation_tb.v "$soc" "$hs" || { echo isolation; return; }
  oracle pe_soc_mt_hs_rx_proto_tb.v     "$soc" "$hs" || { echo proto;     return; }
  oracle pe_soc_mt_hs_rx_arb2_tb.v      "$soc" "$hs" || { echo arb2;      return; }
  oracle pe_soc_mt_hs_rx_rxfifo_tb.v    "$soc" "$hs" || { echo rxfifo;    return; }
  oracle pe_soc_mt_hs_rx_telemetry_tb.v "$soc" "$hs" || { echo telemetry; return; }
  echo SURVIVED
}

echo "=== transceiver mutation sweep v2 (rx + hsrx; 8-oracle superset basket) ==="
v=$(run_basket "$P_RX" "$P_HSRX")
echo "  baseline = $v"
[ "$v" = SURVIVED ] || { echo "BASELINE FAILED ($v) -- aborting"; exit 1; }
echo "  baseline PASS (all 5 oracles green on pristine source)"

killed=0; total=0
record() { # <tag> <id> <fam> <K|SURVIVED> <killer> <desc>
  total=$((total+1))
  if [ "$4" = SURVIVED ]; then
    printf '%s\t%s\t%s\tSURVIVED\t-\t%s\n' "$1" "$2" "$3" "$6" >> "$RESULT"
    echo "  [SURVIVED] $1#$2 $3  $6"
  else
    killed=$((killed+1))
    printf '%s\t%s\t%s\tKILLED\t%s\t%s\n' "$1" "$2" "$3" "$5" "$6" >> "$RESULT"
  fi
}

sweep_target() { # <tag> <src> <slot: rx|hsrx>
  local tag=$1 src=$2 slot=$3 cat n
  cat=$("$PY" -I "$MUT" catalog "$src" "$tag")
  n=$(printf '%s\n' "$cat" | grep -c .)
  echo ""; echo "--- $tag ($src): $n mutants ---"
  local id fam lineno desc mfile verdict
  while IFS=$'\t' read -r id fam lineno desc; do
    [ -z "$id" ] && continue
    mfile="$WORK/mut_${tag}.v"
    "$PY" -I "$MUT" apply "$src" "$tag" "$id" "$mfile" 2>"$WORK/apply.err" || { echo "  [SKIP] $tag#$id apply err"; continue; }
    if [ "$slot" = rx ]; then verdict=$(run_basket "$mfile" "$P_HSRX")
    else                      verdict=$(run_basket "$P_RX"  "$mfile"); fi
    record "$tag" "$id" "$fam" "$([ "$verdict" = SURVIVED ] && echo SURVIVED || echo K)" "$verdict" "$desc"
  done <<EOF
$cat
EOF
}

sweep_target rx   "$ROOT/src/pe_soc_mt_hs_rx.v"  rx
sweep_target hsrx "$ROOT/src/pifo_headsort_rx.v" hsrx

echo ""
echo "================= TRANSCEIVER MUTATION SCORE ================="
pct=$(awk "BEGIN{if($total>0) printf \"%.1f\", 100*$killed/$total; else print 0}")
surv=$((total-killed))
echo "killed/total = $killed/$total  survived=$surv  (${pct}% raw kill-rate)"
echo ""; echo "per-module:"
awk -F'\t' '{m[$1]++; if($4=="KILLED") d[$1]++} END{for(x in m) printf "  %-6s %d/%d\n",x,d[x]+0,m[x]}' "$RESULT" | sort
echo ""; echo "per-family:"
awk -F'\t' '{k[$3]++; if($4=="KILLED") d[$3]++} END{for(f in k) printf "  %-16s %d/%d\n",f,d[f]+0,k[f]}' "$RESULT" | sort
echo ""; echo "survivors:"
awk -F'\t' '$4=="SURVIVED"{printf "  %s#%s %s %s\n",$1,$2,$3,$6}' "$RESULT"
echo ""; echo "full table -> $RESULT"
