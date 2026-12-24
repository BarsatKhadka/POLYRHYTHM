#!/usr/bin/env bash
# run_rtl_proofs.sh -- move the TEMPO safety properties ONTO THE GENERATED RTL with
# yosys + yosys-smtbmc (BMC + temporal k-induction), plus the "teeth" (mutated RTL
# variants that MUST produce a counterexample). Companion to formal/pifo_equiv_synth.ys
# (RTL==post-synth netlist) and formal/TRUST.md (trust base / proof-checking status).
#
#   source local-flow/env.sh     # yosys 0.62 (the version that generated src/pifo.v) + z3
#   bash formal/rtl_smtbmc/run_rtl_proofs.sh
set -u
cd "$(dirname "$0")"
B=build; mkdir -p $B
SRC=../../src
PY="python3 -I"
PASS=0; FAIL=0
ok(){ echo "  [OK]   $1"; PASS=$((PASS+1)); }
bad(){ echo "  [FAIL] $1"; FAIL=$((FAIL+1)); }

prep(){ # $1=fv.v  $2=top  $3=out.smt2  $4..=extra srcs
  local fv=$1 top=$2 smt=$3; shift 3
  # async2sync: resolve clocking so edge-triggered ($past) $check cells can be lowered.
  # chformal -lower: this yosys emits unified $check cells; lower them to the
  # legacy $assert/$assume cells that the write_smt2 backend understands.
  yosys -q -p "read_verilog -sv -DFORMAL $fv $*; prep -top $top -flatten; async2sync; chformal -lower; write_smt2 -wires $smt" 2>&1 \
    | grep -iE "error" && return 1 || return 0
}
# run a proof that must PASS.  mode: bmc N | induct N
must_pass(){ local name=$1 smt=$2 mode=$3 n=$4; local r
  if [ "$mode" = induct ]; then r=$(yosys-smtbmc -i -s z3 -t "$n" "$smt" 2>&1); else r=$(yosys-smtbmc -s z3 -t "$n" "$smt" 2>&1); fi
  echo "$r" | grep -q "Status: PASSED" && ok "$name ($mode $n)" || { bad "$name"; echo "$r"|tail -3; }
}
# run a teeth proof that must FAIL (SAT/cex).
must_cex(){ local name=$1 smt=$2 n=$3
  local r; r=$(yosys-smtbmc -s z3 -t "$n" "$smt" 2>&1)
  echo "$r" | grep -q "Status: FAILED" && ok "TEETH $name -> cex (SAT) as required" || { bad "TEETH $name did NOT fail"; echo "$r"|tail -3; }
}

echo "==== regenerate + verify byte-identity of annotated copies ===="
$PY mk_fv.py $SRC/pifo_headsort.v pifo_headsort assert_headsort_min.vh        $B/pifo_headsort_min_fv.v    >/dev/null
$PY mk_fv.py $SRC/pifo_headsort.v pifo_headsort assert_headsort_sorted.vh     $B/pifo_headsort_sorted_fv.v >/dev/null
$PY mk_fv.py $SRC/pe_soc_mt.v tt_um_barsat_pe_chip_mt assert_mt_isolation.vh    $B/pe_soc_mt_iso_fv.v  >/dev/null
$PY mk_fv.py $SRC/pe_soc_mt.v tt_um_barsat_pe_chip_mt assert_mt_headconfined.vh $B/pe_soc_mt_hc_fv.v   >/dev/null
for f in pifo_headsort_min_fv pifo_headsort_sorted_fv; do $PY mk_fv.py --check $SRC/pifo_headsort.v $B/$f.v || bad "$f not byte-identical"; done
for f in pe_soc_mt_iso_fv pe_soc_mt_hc_fv; do $PY mk_fv.py --check $SRC/pe_soc_mt.v $B/$f.v || bad "$f not byte-identical"; done

echo "==== (1a) head==min + (1c) zero-jitter  [pifo_headsort.v] ===="
prep $B/pifo_headsort_min_fv.v pifo_headsort $B/headsort_min.smt2
must_pass "head==min & zero-jitter: fire==due" $B/headsort_min.smt2 induct 1
must_pass "head==min & zero-jitter: fire==due" $B/headsort_min.smt2 bmc 20

echo "==== (1a) sorted-packed per-thread FIFO (monotone-insert assume)  [pifo_headsort.v] ===="
prep $B/pifo_headsort_sorted_fv.v pifo_headsort $B/headsort_sorted.smt2
must_pass "sorted-packed FIFO" $B/headsort_sorted.smt2 induct 1
must_pass "sorted-packed FIFO (base from reset)" $B/headsort_sorted.smt2 bmc 6

echo "==== (1b) spatial non-interference confinement  [pe_soc_mt.v + pifo.v + sequencer.v] ===="
prep $B/pe_soc_mt_iso_fv.v tt_um_barsat_pe_chip_mt $B/mt_iso.smt2 $SRC/sequencer.v $SRC/pifo.v $SRC/prog_mem_flop.v
must_pass "insert-confined (b1) + pin-confined (b2)" $B/mt_iso.smt2 induct 5
must_pass "insert-confined (b1) + pin-confined (b2)" $B/mt_iso.smt2 bmc 20
prep $B/pe_soc_mt_hc_fv.v tt_um_barsat_pe_chip_mt $B/mt_hc.smt2 $SRC/sequencer.v $SRC/pifo.v $SRC/prog_mem_flop.v
must_pass "head-mask confined to one owner (BMC from reset)" $B/mt_hc.smt2 bmc 16

echo "==== TEETH: mutated RTL that MUST produce a counterexample ===="
# min teeth: ignore the other heads -> head_key no longer the min
$PY mk_teeth.py $SRC/pifo_headsort.v $B/teeth_min_src.v \
   "assign head_key   = min2key(k01, k23, v01, v23);" \
   "assign head_key   = hkey[0]; // TEETH" >/dev/null
$PY mk_fv.py $B/teeth_min_src.v pifo_headsort assert_headsort_min.vh $B/teeth_min_fv.v >/dev/null
prep $B/teeth_min_fv.v pifo_headsort $B/teeth_min.smt2
must_cex "min: head_key=hkey[0]" $B/teeth_min.smt2 8
# zero-jitter teeth: single-port, only the global-min head fires -> a due non-min head is delayed
$PY mk_teeth.py $SRC/pifo_headsort.v $B/teeth_zj_src.v \
   "            if (due[k]) begin" \
   "            if (due[k] && (k == head_tid)) begin // TEETH" >/dev/null
$PY mk_fv.py $B/teeth_zj_src.v pifo_headsort assert_headsort_min.vh $B/teeth_zj_fv.v >/dev/null
prep $B/teeth_zj_fv.v pifo_headsort $B/teeth_zj.smt2
must_cex "zero-jitter: only min head fires" $B/teeth_zj.smt2 8
# sorted teeth: drop the monotone-insert assume -> sorted invariant breaks
$PY mk_fv.py $SRC/pifo_headsort.v pifo_headsort assert_headsort_sorted_teeth.vh $B/teeth_sorted_fv.v >/dev/null
prep $B/teeth_sorted_fv.v pifo_headsort $B/teeth_sorted.smt2
must_cex "sorted without monotone assume" $B/teeth_sorted.smt2 8
# insert-confine teeth: drop the ownership-mask intersection
$PY mk_teeth.py $SRC/pe_soc_mt.v $B/teeth_ins_src.v \
   "wire [15:0] ins_mask   = raw_mask & own(cur);                 // confine to owned pins" \
   "wire [15:0] ins_mask   = raw_mask; // TEETH drop own()" >/dev/null
$PY mk_fv.py $B/teeth_ins_src.v tt_um_barsat_pe_chip_mt assert_mt_isolation.vh $B/teeth_ins_fv.v >/dev/null
prep $B/teeth_ins_fv.v tt_um_barsat_pe_chip_mt $B/teeth_ins.smt2 $SRC/sequencer.v $SRC/pifo.v $SRC/prog_mem_flop.v
must_cex "insert-confine: drop own()" $B/teeth_ins.smt2 6
# pin-confine teeth: overwrite all pins ignoring head_mask
$PY mk_teeth.py $SRC/pe_soc_mt.v $B/teeth_pin_src.v \
   "        pins <= (pins & ~head_mask) | (head_values & head_mask);" \
   "        pins <= head_values; // TEETH ignore mask" >/dev/null
$PY mk_fv.py $B/teeth_pin_src.v tt_um_barsat_pe_chip_mt assert_mt_isolation.vh $B/teeth_pin_fv.v >/dev/null
prep $B/teeth_pin_fv.v tt_um_barsat_pe_chip_mt $B/teeth_pin.smt2 $SRC/sequencer.v $SRC/pifo.v $SRC/prog_mem_flop.v
must_cex "pin-confine: ignore head_mask" $B/teeth_pin.smt2 6

echo "============================================================"
echo "SUMMARY: $PASS ok, $FAIL bad"
[ "$FAIL" -eq 0 ] && echo "ALL RTL PROOFS + TEETH AS EXPECTED" || echo "SOME CHECKS UNEXPECTED"
exit $FAIL
