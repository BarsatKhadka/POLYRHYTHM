#!/usr/bin/env python3
# ============================================================================
# E7 TEMPORAL isolation -- DYNAMIC / REPLENISHMENT proof (companion to
# formal/temporal_isolation_z3.py).
#
# WHY THIS FILE EXISTS (the objection it answers):
#   temporal_isolation_z3.py::prove_bounded_jitter bounds the foreign blockers
#   over ONE INSTANTANEOUS snapshot: `foreign_blockers <= nfv <= QF`. A reviewer
#   rightly notes that a snapshot bound does NOT by itself bound CUMULATIVE
#   interference: while the victim appointment A waits to fire, foreign threads
#   keep INSERTING new appointments (replenishment). One must show that
#   replenishment-over-time cannot keep delaying A past the bound.
#
# THE DESIGN PROPERTY THAT MAKES THE BOUND HOLD UNDER REPLENISHMENT:
#   Appointment keys are ABSOLUTE fire-times. In the RTL (src/pe_soc_mt.v:167)
#       ins_key = c_now + delay,  delay >= 0,
#   and the time base only advances (tb <= tb+1, line 192). So every inserted
#   key is >= the current time base at the moment of insertion -- you cannot
#   schedule into the past. Once A is DUE (tb >= ka), every newly-inserted
#   foreign key satisfies  key >= tb >= ka.  And the sorted-shift PIFO insert
#   (rtl/pifo.ml: a cell counts as "before" the newcomer iff key(cell) <= ins_key)
#   places an EQUAL key AFTER the entries already present -- so an inserted key
#   == ka lands AFTER A, and an inserted key > ka sorts after A. Hence NO
#   post-due foreign insert can sort strictly before A: replenishment lands
#   BEHIND A. The only entries that fire before A are those already ahead of it
#   when it became due -- capped by foreign-in-flight <= QF (the quota bound).
#   With one pop/cycle, A therefore fires within QF cycles of its due time, for
#   ANY adversarial insert schedule thereafter.
#
# This file proves that with a DYNAMIC, bounded-K, adversarial model: z3 chooses
# the initial ahead-count AND every cycle's foreign insert keys to MAXIMISE A's
# delay, subject only to (quota) and (key >= tb at insertion). We prove no such
# adversary delays A beyond QF cycles. The negative control drops the key>=tb
# invariant and shows the delay then becomes unbounded (sat) -- i.e. the
# absolute-time property is load-bearing, just as the quota is.
#
# Run:  python3 formal/temporal_isolation_dynamic_z3.py
# ============================================================================
from z3 import (Solver, Int, Bool, If, And, Or, Not, Sum, sat, unsat, IntVal,
                ForAll, Implies)

DEPTH = 16
N     = 4
QUOTA = 3
POOL  = DEPTH - N * QUOTA               # = 4
QF    = (N - 1) * QUOTA + POOL          # = 13  (max foreign in-flight ahead of A)
INS_PER_CYCLE = DEPTH                   # adversary insert RATE, set absurdly high
                                        # (>> the real 1 issue/cycle round-robin)
                                        # to show the bound is RATE-INDEPENDENT.

# ---------------------------------------------------------------------------
# LEMMA (replenishment lands behind A): once tb >= ka, any key >= tb is >= ka,
# so it cannot sort strictly before A. Proved for ALL tb, ka, key.
# ---------------------------------------------------------------------------
def prove_replenishment_behind():
    s = Solver()
    tb, ka, key = Int("tb"), Int("ka"), Int("key")
    s.add(tb >= ka)          # A is due
    s.add(key >= tb)         # absolute-time insert invariant (ins_key = now+delay)
    s.add(key < ka)          # try to land strictly before A
    ok = (s.check() == unsat)
    print(f"  [L] replenishment-lands-behind: {'PROVEN' if ok else 'FAILED'} -- "
          f"tb>=ka & key>=tb  =>  key>=ka (no post-due insert sorts before A)  "
          f"[{'unsat' if ok else s.model()}]")
    return ok

# ---------------------------------------------------------------------------
# DYNAMIC adversarial trace. State variable `ahead[c]` = number of foreign
# entries that still sort strictly before A at the start of cycle c.
#   ahead[0] = B0,  0 <= B0 <= QF                 (quota bound at due time)
# Each cycle (until A fires):
#   - one pop removes the global min; while ahead>0 the global min is a
#     before-A entry (before-A entries carry the smallest keys / lowest ties),
#     so a pop decrements `ahead` by 1;
#   - the adversary inserts up to INS_PER_CYCLE foreign entries, each with a FREE
#     key constrained only by key >= tb[c]; `add_before[c]` = how many of them
#     sort strictly before A = count(key < ka). z3 derives this (not assumed).
#   ahead[c+1] = ahead[c] - (1 if ahead[c] > 0 else 0) + add_before[c]
#   A fires at the first cycle where ahead == 0.
# We set ka=0 WLOG and tb[c] = c (due at c=0; tb advances 1/cycle), so the
# insert constraint is key >= c. The adversary maximises delay.
# Claim: for ALL adversary choices, ahead[c] = 0 for some c <= QF.
# Refutation form: assert ahead[c] > 0 for all c in [0..QF]  -> expect UNSAT.
# ---------------------------------------------------------------------------
def prove_dynamic_bound(absolute_time=True, horizon=None):
    K = horizon if horizon is not None else QF
    # A's key is a positive constant KA, comfortably above QF so the key range
    # [0, KA) that would sort BEFORE A is non-empty -- otherwise the negative
    # control (keys allowed < KA) has nothing to insert and looks falsely safe.
    KA = 1000
    s = Solver()
    ka = IntVal(KA)                      # A's absolute fire-time; A is due from cycle 0
    ahead = [Int(f"ahead{c}") for c in range(K + 2)]
    s.add(ahead[0] >= 0, ahead[0] <= QF) # quota bound on foreign entries ahead at due

    for c in range(K + 1):
        tb_c = IntVal(KA + c)            # time base at cycle c: due at c=0 (tb>=ka), +1/cyc
        # adversary's inserts this cycle: free keys, each >= tb_c iff absolute_time
        add_terms = []
        for j in range(INS_PER_CYCLE):
            k = Int(f"k_{c}_{j}")
            if absolute_time:
                s.add(k >= tb_c)         # cannot schedule into the past
            else:
                s.add(k >= 0)            # NEGATIVE CONTROL: no absolute-time rule
            add_terms.append(If(k < ka, 1, 0))   # lands strictly before A?
        add_before = Sum(add_terms)
        popped = If(ahead[c] > 0, IntVal(1), IntVal(0))
        s.add(ahead[c + 1] == ahead[c] - popped + add_before)

    # try to find an adversary keeping A blocked through cycle K
    s.add(And([ahead[c] > 0 for c in range(K + 1)]))
    r = s.check()
    return r

def run():
    print("E7 temporal isolation -- DYNAMIC (continuously-replenishing adversary)")
    print(f"  model: DEPTH={DEPTH}, N={N}, QUOTA={QUOTA}, QF={QF}; "
          f"adversary inserts up to {INS_PER_CYCLE}/cycle with FREE keys")
    results = []

    results.append(prove_replenishment_behind())

    # Main property: with the absolute-time rule, A fires by cycle QF for ALL
    # adversaries (no trace keeps `ahead` > 0 through QF).
    r = prove_dynamic_bound(absolute_time=True, horizon=QF)
    ok_main = (r == unsat)
    print(f"  [D] dynamic bound (absolute-time keys): {'PROVEN' if ok_main else 'FAILED'} -- "
          f"no continuously-inserting adversary delays A past QF={QF} cycles "
          f"({'unsat' if ok_main else 'COUNTEREXAMPLE: '+str(r)})")
    results.append(ok_main)

    # Stronger: even over a horizon far beyond QF, A must have fired by QF, so a
    # trace blocked through 3*QF is also impossible (guards against slow leak).
    r2 = prove_dynamic_bound(absolute_time=True, horizon=3 * QF)
    ok_long = (r2 == unsat)
    print(f"  [D'] dynamic bound over 3*QF horizon: {'PROVEN' if ok_long else 'FAILED'} -- "
          f"A still cannot be blocked past QF ({'unsat' if ok_long else 'sat'})")
    results.append(ok_long)

    # Negative control: drop the absolute-time rule (allow scheduling in the
    # past). Now the adversary CAN keep inserting before-A keys -> A blocked
    # through QF -> sat. Shows the absolute-time property is load-bearing.
    r3 = prove_dynamic_bound(absolute_time=False, horizon=QF)
    ok_neg = (r3 == sat)
    print(f"  [N] negative control (no absolute-time rule): "
          f"{'OK (sat)' if ok_neg else 'UNEXPECTED'} -- without key>=tb a "
          f"replenishing adversary delays A past QF ({'sat' if r3==sat else r3})")
    results.append(ok_neg)

    if all(results):
        print("\nALL DYNAMIC TEMPORAL-ISOLATION PROPERTIES PROVEN. The QF-cycle bound")
        print("SURVIVES a continuously-inserting adversary: because inserted keys are")
        print("absolute fire-times >= the current time base, post-due foreign inserts")
        print("sort BEHIND the victim, so replenishment cannot add to the entries ahead")
        print("of it. Only the <=QF entries already ahead at due time fire first, and")
        print("one pop/cycle clears them within QF cycles -- regardless of insert rate.")
        return 0
    print("\nA property FAILED -- see above.")
    return 1

if __name__ == "__main__":
    raise SystemExit(run())
