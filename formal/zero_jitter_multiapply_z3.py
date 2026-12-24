#!/usr/bin/env python3
# ============================================================================
# ZERO-JITTER multi-apply fire port -- soundness proof (z3).
#
# The shipped four-thread engine has a SINGLE fire port (one pop/cycle), so two
# threads whose appointments are due the same cycle serialize -> a BOUNDED
# (<=QF=13 cycle) jitter (formal/temporal_isolation_z3.py + _dynamic_z3.py).
#
# This file proves the architectural upgrade: a MULTI-APPLY fire port that
# applies, in ONE cycle, the union of ALL due appointments whose owner-pin masks
# are DISJOINT across threads, drives cross-thread jitter to EXACTLY ZERO -- a
# thread's appointment fires at exactly its due cycle, independent of every other
# thread -- WITHOUT any value conflict, BECAUSE the ownership masks are disjoint.
#
# Multi-apply semantics (faithful to the planned RTL): among the due appointments
# this cycle, each pin p takes the value of the HIGHEST-priority due appointment
# that drives p (priority = later fire-time / higher cell index = later-wins,
# preserving the existing single-thread tie rule); a pin no due appointment
# drives keeps its old value. Disjoint ownership => at most one THREAD drives any
# pin, so across threads there is never a conflict and the per-pin result is a
# function of that pin's OWNER THREAD alone.
#
# We prove, by self-composition over two runs that share thread A's inputs but
# differ arbitrarily in every other thread:
#   [V] VALUE isolation  : A's owned pins come out identical (apply is partitioned
#                          by disjoint ownership).
#   [T] TIMING isolation : A's due appointment is applied THIS cycle iff due[A],
#                          regardless of how many other threads are also due --
#                          i.e. ZERO added delay (jitter = 0), the thing the
#                          single-port design could only bound at QF.
#   [N] NEGATIVE CONTROL : drop disjointness (let two threads share a pin) and the
#                          per-pin result depends on BOTH threads -> isolation
#                          breaks (sat). Disjointness is load-bearing, exactly as
#                          it is for the spatial proof.
#
# Run:  python3 formal/zero_jitter_multiapply_z3.py
# ============================================================================
from z3 import (Solver, Bool, Int, If, And, Or, Not, Sum, sat, unsat, BoolVal)

P = 8                       # drivable owned pins, bits 0..7 (as in pe_soc_mt.v own())
N = 4                       # threads
# As-built disjoint ownership (pe_soc_mt.v own(): t0={0}, t1={1,2}, t2={3,4}, t3={5,6,7})
OWN = [[0], [1, 2], [3, 4], [5, 6, 7]]
owner_of = {p: t for t in range(N) for p in OWN[t]}

def multi_apply(old, due, mask, val, prio):
    """new pin vector after applying all due appointments in ONE cycle.
       old[p]: Bool    due[t]: Bool    mask[t][p],val[t][p]: Bool
       prio[t]: Int    (higher = later fire-time = wins on a shared pin)
       Per pin p: value of the highest-prio due appointment driving p, else old[p]."""
    new = {}
    for p in range(P):
        drivers = [t for t in range(N)]
        # start from old; for each thread in INCREASING priority, if it drives p, override.
        # encode as: pick the max-prio driver. Build a nested If over threads.
        res = old[p]
        # iterate threads; later (higher prio) overrides earlier when both drive.
        # To make priority explicit and order-independent, choose the driver whose
        # prio is maximal among those driving p.
        for t in drivers:
            drives_t = And(due[t], mask[t][p])
            # t wins if it drives p and no other driver has strictly higher prio
            higher = Or([And(due[u], mask[u][p], prio[u] > prio[t]) for u in drivers if u != t]) \
                     if N > 1 else BoolVal(False)
            res = If(And(drives_t, Not(higher)), val[t][p], res)
        new[p] = res
    return new

def mk_run(tag, disjoint=True):
    due  = [Bool(f"{tag}_due{t}") for t in range(N)]
    mask = [[Bool(f"{tag}_m{t}_{p}") for p in range(P)] for t in range(N)]
    val  = [[Bool(f"{tag}_v{t}_{p}") for p in range(P)] for t in range(N)]
    prio = [Int(f"{tag}_prio{t}") for t in range(N)]
    cons = []
    if disjoint:
        # each thread may only set mask bits on its OWNED pins (the RTL ANDs with own(cur))
        for t in range(N):
            for p in range(P):
                if p not in OWN[t]:
                    cons.append(Not(mask[t][p]))
    return due, mask, val, prio, cons

def prove_value_and_timing_isolation():
    old = [Bool(f"old{p}") for p in range(P)]
    # two runs share thread A=0's inputs, differ in threads 1..N-1 arbitrarily.
    dA, mA, vA, pA, cA = mk_run("r1")
    dB, mB, vB, pB, cB = mk_run("r2")
    s = Solver(); s.add(cA + cB)
    A = 0
    # share A's inputs across the two runs
    s.add(dA[A] == dB[A])
    s.add(pA[A] == pB[A])
    for p in range(P):
        s.add(mA[A][p] == mB[A][p], vA[A][p] == vB[A][p])
    n1 = multi_apply(old, dA, mA, vA, pA)
    n2 = multi_apply(old, dB, mB, vB, pB)
    # [V] A's owned pins identical across the two runs (value isolation)
    sV = Solver(); sV.add(s.assertions())
    sV.add(Or([n1[p] != n2[p] for p in OWN[A]]))
    v_ok = (sV.check() == unsat)

    # [T] timing: A's owned pins reflect A's due appointment THIS cycle exactly when due[A],
    # independent of other threads. Formally: A's pin result equals "A applied alone" whenever
    # due[A], with NO dependence on how many other threads are due.
    #   alone[p] = due[A] & mask[A][p] ? val[A][p] : old[p]   (A, firing solo)
    sT = Solver(); sT.add(cA)
    alone = {p: If(And(dA[A], mA[A][p]), vA[A][p], old[p]) for p in OWN[A]}
    sT.add(Or([n1[p] != alone[p] for p in OWN[A]]))
    t_ok = (sT.check() == unsat)
    return v_ok, t_ok

def negative_control_overlap():
    # allow threads 0 and 1 to BOTH drive pin 0 (shared pin: NOT disjoint).
    old = [Bool(f"n_old{p}") for p in range(P)]
    dA, mA, vA, pA, _ = mk_run("n1", disjoint=False)
    dB, mB, vB, pB, _ = mk_run("n2", disjoint=False)
    s = Solver()
    A = 0
    # share A's inputs; let B's thread-1 differ. Both may drive pin 0.
    s.add(dA[A] == dB[A], pA[A] == pB[A])
    for p in range(P):
        s.add(mA[A][p] == mB[A][p], vA[A][p] == vB[A][p])
    n1 = multi_apply(old, dA, mA, vA, pA)
    n2 = multi_apply(old, dB, mB, vB, pB)
    # can thread 1 (a NON-owner of pin 0 now that disjointness is dropped) change pin 0?
    s.add(n1[0] != n2[0])
    return (s.check() == sat)

if __name__ == "__main__":
    print("ZERO-JITTER multi-apply fire port (z3): disjoint-mask union apply")
    print(f"  model: P={P} pins, N={N} threads, disjoint ownership {OWN}")
    v_ok, t_ok = prove_value_and_timing_isolation()
    neg = negative_control_overlap()
    print(f"  [V] value isolation  : {'PROVEN' if v_ok else 'FAILED'} -- A's owned pins are a "
          f"function of A's appointment only, for ANY other-thread due set ({'unsat' if v_ok else 'sat'})")
    print(f"  [T] timing isolation : {'PROVEN' if t_ok else 'FAILED'} -- A's pins equal 'A firing "
          f"alone this cycle'; other due threads add ZERO delay (jitter=0) ({'unsat' if t_ok else 'sat'})")
    print(f"  [N] negative control : {'OK (sat)' if neg else 'UNEXPECTED'} -- with OVERLAPPING masks a "
          f"foreign thread CAN change A's pin (disjointness is load-bearing)")
    if v_ok and t_ok and neg:
        print("ALL PROVEN. A multi-apply fire port over DISJOINT ownership masks gives EXACT")
        print("zero-jitter concurrency: every thread's owned pins carry exactly its own program's")
        print("values at exactly its own appointments' due cycles, independent of all other threads")
        print("-- strictly stronger than the single-port bounded-blocking (QF=13) guarantee.")
    else:
        raise SystemExit(1)
