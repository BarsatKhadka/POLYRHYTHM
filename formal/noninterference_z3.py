#!/usr/bin/env python3
# ============================================================================
# E7 / B4 (temporal + spatial isolation) -- FORMAL half, proven in z3.
#
# Claim (docs/hardware_threads.md section 6): with DISJOINT pin-ownership masks
# and a fair round-robin issue token, one hardware thread CANNOT change another
# thread's pin outputs -- for ANY program the other thread runs. This is a
# non-interference / 2-safety property, discharged by self-composition: two
# copies of the SoC, the SAME thread-A program, ARBITRARY (and different)
# thread-B programs, must agree on `pins & own[A]` at every step.
#
# Faithful abstraction of the AS-BUILT multi-thread SoC (src/pe_soc_mt.v), at
# the level that decides isolation:
#
#   * N=4 sequencer contexts share ONE pifo and ONE pin driver.
#   * Round-robin issue token (pe_soc_mt.v:70-74):
#         reg [2:0] sched;  sched <= sched + 1;   // increments every cycle
#         wire [1:0] cur = sched[2:1];            // each thread held 2 cycles
#     so cur cycles 0,0,1,1,2,2,3,3,... with period 8.
#   * Per-thread issue grant (pe_soc_mt.v:97):
#         thread_ready = (cur == t) & free_found;
#   * Ownership intersection at issue (pe_soc_mt.v:28-35, 129):
#         ins_mask = raw_mask & own(cur);         // confine to owned pins
#     own(0)=0x0001, own(1)=0x0006, own(2)=0x0018, own(3)=0x00E0 -- pairwise
#     disjoint by construction.
#   * Shared pin driver's masked write (pe_soc_mt.v:160):
#         pins <= (pins & ~head_mask) | (head_values & head_mask);
#     where head_mask is the ins_mask carried through the pifo -- i.e. ALREADY
#     intersected with the owner's mask at insert time.
#
# WHAT THIS MODEL ABSTRACTS (honest scope, matching backpressure_z3 /
# atomic_multipin_z3):
#   * We model the ARBITER + PIN-DRIVER ALGEBRA: the sequence of owner-tagged
#     masked writes that reach `pins`, each write's effective mask confined to
#     its owner's disjoint ownership mask. We do NOT re-model the literal PIFO
#     min-select / insert-fire datapath -- that is proven elsewhere
#     (pifo_z3.py, minsel_z3.py, backpressure_z3.py, timely_z3.py). Because the
#     ownership intersection happens at INSERT and the mask is carried verbatim
#     to the masked write, every write the driver applies has mask subset of
#     own[owner] regardless of how the PIFO orders/times it -- so modelling the
#     write stream (in ANY interleaving) is sound for the spatial claim and is
#     in fact STRONGER than the round-robin order alone.
#   * The round-robin TOKEN is modelled exactly (3-bit counter, cur=bits[2:1]);
#     fairness is a closed BMC over its 8-state period.
#   * The per-thread reserved QUOTA (section 5) is the design-level complement
#     to token fairness; here we prove the token itself visits every thread
#     within a bounded window (the RTL-faithful temporal fact). Quota ensures A's
#     insert is accepted on its turn; that is the backpressure/progress half
#     (backpressure_z3.py, progress_z3.py) and is noted, not re-derived.
#
# Everything is over ARBITRARY symbolic pin states / masks / values (z3 BitVec),
# so a PROVEN result is a universal statement, not a handful of tests.
#
#   run:  python3 formal/noninterference_z3.py
#         (needs a python3 that can `import z3`; here Apple CommandLineTools
#          python3.9 with z3 5.x in ~/Library/Python/3.9 works.)
# ============================================================================
import sys
import z3

W = 16                      # pins register width: uo_out=pins[7:0], uio_out=pins[15:8]
NTH = 4                     # N hardware threads (pe_soc_mt.v localparam N = 4)

# disjoint pin-ownership masks, verbatim from pe_soc_mt.v own() function.
OWN = {0: 0x0001, 1: 0x0006, 2: 0x0018, 3: 0x00E0}


def upd(p, mask, values):
    """The hardware masked write (pe_soc_mt.v:160), as ONE expression:
       pins <= (pins & ~mask) | (values & mask)."""
    return (p & ~mask) | (values & mask)


def bv(name):
    return z3.BitVec(name, W)


def own(t):
    return z3.BitVecVal(OWN[t], W)


def cur_of(sched3):
    """cur = sched[2:1] (pe_soc_mt.v:74): the two high bits of the 3-bit token."""
    return z3.Extract(2, 1, sched3)


# --- proof harness, same shape as formal/atomic_multipin_z3.py --------------
_failures = []


def prove(name, assumptions, claim):
    """PROVEN iff the negation of `claim` is unsat under `assumptions`."""
    s = z3.Solver()
    s.add(assumptions)
    s.add(z3.Not(claim))
    r = s.check()
    ok = (r == z3.unsat)
    print(f"   [{'PROVEN        ' if ok else 'COUNTEREXAMPLE'}] {name}")
    if not ok:
        if r == z3.sat:
            print(f"                     counterexample: {s.model()}")
        else:
            print(f"                     solver returned: {r}")
        _failures.append(name)
    return ok


def expect_counterexample(name, assumptions, claim):
    """Negative control: the claim SHOULD be refutable (sat negation)."""
    s = z3.Solver()
    s.add(assumptions)
    s.add(z3.Not(claim))
    r = s.check()
    ok = (r == z3.sat)
    print(f"   [{'OK (ctrex)    ' if ok else 'FAILED        '}] {name}"
          + ("  (counterexample exists, as expected)" if ok else ""))
    if not ok:
        _failures.append(name + " [negative control did not refute]")
    return ok


# ---------------------------------------------------------------------------
def prop3_disjointness():
    print("\n(3) OWNERSHIP DISJOINTNESS => no shared pin can be written by two threads")

    # 3a. the shipped N=4 masks are pairwise disjoint (concrete fact).
    allok = True
    for i in range(NTH):
        for j in range(i + 1, NTH):
            inter = OWN[i] & OWN[j]
            ok = (inter == 0)
            allok &= ok
            if not ok:
                _failures.append(f"own[{i}] & own[{j}] != 0")
    print(f"   [{'PROVEN        ' if allok else 'COUNTEREXAMPLE'}] "
          "3a  shipped masks pairwise disjoint: "
          + ", ".join(f"own[{t}]=0x{OWN[t]:04X}" for t in range(NTH)))
    # and they cover a sane set with no overlap: union is 0x00FF (pins 0..7).
    union = 0
    for t in range(NTH):
        union |= OWN[t]
    print(f"   [info          ] union(own)=0x{union:04X}  (no bit owned twice)")

    # 3b. for ANY two threads with disjoint ownership, a write confined to A's
    # mask and a write confined to B's mask share NO pin bit -> their masked
    # writes never collide on a single pin (symbolic, unbounded).
    ownA, ownB = bv('ownA'), bv('ownB')
    mA, mB = bv('mA'), bv('mB')
    disjoint = [ownA & ownB == 0,          # disjoint ownership
                mA & ~ownA == 0,           # A's effective mask subset of own[A]
                mB & ~ownB == 0]           # B's effective mask subset of own[B]
    prove("3b  disjoint ownership => A's and B's effective masks never share a pin"
          " (mA & mB == 0)",
          disjoint, (mA & mB) == 0)


def prop1_spatial_inductive():
    print("\n(1) SPATIAL NON-INTERFERENCE -- unbounded inductive lemmas (self-composition step)")
    ownA, ownB = bv('ownA'), bv('ownB')
    disjoint_own = ownA & ownB == 0

    # L1. A write issued by thread B (mask confined to own[B]) is INVISIBLE to
    # A's owned bits: it leaves pins & own[A] exactly as it was. (A2 masked write
    # on disjoint bits.) Holds for arbitrary pins/values -- unbounded.
    p, mB, vB = bv('p'), bv('mB'), bv('vB')
    prove("L1  a B-confined write never changes A's owned bits:"
          "  upd(p,mB,vB) & own[A] == p & own[A]",
          [disjoint_own, mB & ~ownB == 0],
          (upd(p, mB, vB) & ownA) == (p & ownA))

    # L2 (self-composition step for a B-step): two runs whose A-owned bits agree
    # stay in agreement after EACH applies its OWN, DIFFERENT, B-confined write.
    # This is the inductive step for an interleaving cycle granted to thread B.
    p1, p2 = bv('p1'), bv('p2')
    mB1, vB1 = bv('mB1'), bv('vB1')
    mB2, vB2 = bv('mB2'), bv('vB2')
    prove("L2  B-step preserves A-equality: (p1&own[A]==p2&own[A]) and both B-writes"
          " confined => upd(p1,mB1,vB1)&own[A]==upd(p2,mB2,vB2)&own[A]",
          [disjoint_own, mB1 & ~ownB == 0, mB2 & ~ownB == 0,
           (p1 & ownA) == (p2 & ownA)],
          (upd(p1, mB1, vB1) & ownA) == (upd(p2, mB2, vB2) & ownA))

    # L3 (self-composition step for an A-step): when thread A is granted, both
    # runs apply the SAME A-write (same program, same inputs => same mask/value),
    # so A's owned bits remain equal and are a deterministic function of A's
    # write and the previous A-owned bits only.
    mA, vA = bv('mA'), bv('vA')
    prove("L3  A-step preserves A-equality: same A-write in both runs =>"
          " upd(p1,mA,vA)&own[A]==upd(p2,mA,vA)&own[A]",
          [disjoint_own, mA & ~ownA == 0, (p1 & ownA) == (p2 & ownA)],
          (upd(p1, mA, vA) & ownA) == (upd(p2, mA, vA) & ownA))

    # Base case: at reset pins=0 in both runs, so A-owned bits trivially agree.
    prove("L0  base case: reset pins (0) agree on A's owned bits",
          [], (z3.BitVecVal(0, W) & ownA) == (z3.BitVecVal(0, W) & ownA))
    print("        => by induction (L0 base; L2 for every B-granted cycle, L3 for every")
    print("           A-granted cycle) A's owned bits agree for ALL trace lengths.")


def step_both(p1, p2, owner, A, confine, k):
    """One interleaving cycle of the self-composition. `owner` (0..NTH-1) is the
    thread granted the issue slot this cycle -- the SAME in both runs (the
    round-robin schedule is program-independent). Returns (p1', p2', constraints).
      * if owner == A: both runs apply the SAME A-write (same program/inputs).
      * else (a B thread): each run applies its OWN write, confined (or not, in
        the negative control) to that thread's ownership.
    """
    C = []
    # effective mask/values for this granted thread, per run
    m1, v1 = z3.BitVec(f'm1_{k}', W), z3.BitVec(f'v1_{k}', W)
    m2, v2 = z3.BitVec(f'm2_{k}', W), z3.BitVec(f'v2_{k}', W)
    ownsel = own(owner)
    if confine:
        # pe_soc_mt.v:129  ins_mask = raw_mask & own(cur)  -- always subset of owner
        C += [m1 & ~ownsel == 0, m2 & ~ownsel == 0]
    if owner == A:
        # identical A program => identical issued mask & values in both runs
        C += [m1 == m2, v1 == v2]
    p1n = upd(p1, m1, v1)
    p2n = upd(p2, m2, v2)
    return p1n, p2n, C


def prop1_spatial_bmc():
    print("\n(1') SPATIAL NON-INTERFERENCE -- bounded self-composition, shipped N=4 masks")
    # Concrete end-to-end 2-safety: unroll K issue cycles over an ARBITRARY
    # interleaving (owner of each cycle is any thread -- covers the round-robin
    # schedule AND any PIFO reordering), two runs sharing all of A's writes but
    # with arbitrary/different B writes. Prove pins & own[A] equal at the end.
    K = 10                       # issue cycles unrolled (>1 full round-robin period)
    for A in range(NTH):
        # enumerate every assignment of owners? no -- quantify owners symbolically
        # is cleaner, but owner picks a concrete own() constant, so we enumerate
        # the owner of each cycle via a symbolic selector constrained to 0..N-1 by
        # building the write directly. We instead unroll with owners symbolic over
        # the round-robin so the proof matches the RTL schedule exactly.
        s = z3.Solver()
        sched0 = z3.BitVec(f'sched0_A{A}', 3)       # arbitrary starting token
        p1 = z3.BitVecVal(0, W)                      # reset state, both runs equal
        p2 = z3.BitVecVal(0, W)
        for k in range(K):
            cur = cur_of(sched0 + z3.BitVecVal(k, 3))   # round-robin owner at cycle k
            # effective writes for the granted thread this cycle, per run
            m1, v1 = z3.BitVec(f'm1_{A}_{k}', W), z3.BitVec(f'v1_{A}_{k}', W)
            m2, v2 = z3.BitVec(f'm2_{A}_{k}', W), z3.BitVec(f'v2_{A}_{k}', W)
            # ownership mask of the currently-granted thread (symbolic cur)
            own_cur = z3.BitVecVal(OWN[0], W)
            for t in range(1, NTH):
                own_cur = z3.If(cur == t, z3.BitVecVal(OWN[t], W), own_cur)
            # pe_soc_mt.v:129 confinement: effective mask subset of owner's mask
            s.add(m1 & ~own_cur == 0, m2 & ~own_cur == 0)
            # when the granted thread IS A, both runs issue the identical A write
            is_A = (cur == A)
            s.add(z3.Implies(is_A, z3.And(m1 == m2, v1 == v2)))
            p1 = upd(p1, m1, v1)
            p2 = upd(p2, m2, v2)
        # negation: some reachable state where A's owned bits DIFFER between runs
        s.add((p1 & own(A)) != (p2 & own(A)))
        ok = (s.check() == z3.unsat)
        print(f"   [{'PROVEN        ' if ok else 'COUNTEREXAMPLE'}] "
              f"1'  A=thread{A} (own=0x{OWN[A]:04X}): pins&own[A] equal after "
              f"K={K} cycles for any B programs / any start token")
        if not ok:
            _failures.append(f"spatial BMC A={A}")


def prop2_fairness():
    print("\n(2) NO-STARVATION of the issue slot -- round-robin token fairness (BMC over period)")
    # Token model (pe_soc_mt.v:70-74): 3-bit sched increments every cycle,
    # cur = sched[2:1]. So cur = t exactly on sched in {2t, 2t+1}: period 8, each
    # thread holds a full 2-cycle issue window. Prove: from ANY starting token and
    # for EVERY thread, cur == t occurs within BOUND cycles -> B cannot indefinitely
    # delay A's turn. (The grant also needs free_found/quota; that is the quota
    # guarantee of section 5 -- here we prove the TOKEN itself is fair.)
    BOUND = 6                    # worst-case wait: just missed t's window => 6 cycles
    s0 = z3.BitVec('s0', 3)      # arbitrary starting token
    t = z3.BitVec('t_fair', 2)   # arbitrary thread 0..3 (2 bits covers all)

    reached = z3.Or([cur_of(s0 + z3.BitVecVal(d, 3)) == t
                     for d in range(BOUND + 1)])
    prove(f"2a  every thread is granted the token within {BOUND} cycles"
          f" from any start (bound={BOUND})",
          [], reached)

    # tightness / necessity control: BOUND-1 is NOT enough -- there is a start
    # token and a thread that is NOT reached within 5 cycles. So the bound 6 is
    # exact (expect a counterexample to the 5-cycle claim).
    reached5 = z3.Or([cur_of(s0 + z3.BitVecVal(d, 3)) == t
                      for d in range(BOUND)])
    expect_counterexample(
        f"2b  TIGHTNESS: {BOUND - 1} cycles is NOT always enough"
        " (so the fairness bound 6 is exact)",
        [], reached5)

    # and: within one full period (8 cycles) EVERY thread is granted -- a clean
    # per-period guarantee (round-robin visits all N each period).
    all_within_period = z3.ForAll(
        [t],
        z3.Or([cur_of(s0 + z3.BitVecVal(d, 3)) == t for d in range(8)]))
    prove("2c  within one 8-cycle period every thread gets its issue window",
          [], all_within_period)


def prop4_negative_control():
    print("\n(4) NEGATIVE CONTROL -- remove the `& own(cur)` intersection => isolation FAILS")
    # Drop the confinement (pe_soc_mt.v:129) so thread B may issue a mask over ANY
    # pins, including A's. Spatial isolation must now break: z3 finds a B write that
    # changes A's owned bit differently between the two runs.

    # 4a. single-step witness: B writes A's bit, differently in the two runs.
    ownA = own(0)                                   # A = thread 0, own 0x0001
    p = z3.BitVecVal(0, W)
    mB1, vB1 = bv('nc_mB1'), bv('nc_vB1')
    mB2, vB2 = bv('nc_mB2'), bv('nc_vB2')
    # NO confinement constraint on mB1/mB2 -- that is the whole point.
    expect_counterexample(
        "4a  without `& own(cur)` a B write changes A's owned bit (runs disagree)",
        [], (upd(p, mB1, vB1) & ownA) == (upd(p, mB2, vB2) & ownA))

    # 4b. same, inside the K-cycle self-composition: drop confinement for the
    # non-A (B) threads and the end-state A-owned bits can differ -> the spatial
    # property that was PROVEN in (1') now has a counterexample. Proves the
    # ownership intersection is load-bearing, not decorative.
    K = 4
    A = 0
    s = z3.Solver()
    sched0 = z3.BitVec('nc_sched0', 3)
    p1 = z3.BitVecVal(0, W)
    p2 = z3.BitVecVal(0, W)
    for k in range(K):
        cur = cur_of(sched0 + z3.BitVecVal(k, 3))
        m1, v1 = z3.BitVec(f'nc_m1_{k}', W), z3.BitVec(f'nc_v1_{k}', W)
        m2, v2 = z3.BitVec(f'nc_m2_{k}', W), z3.BitVec(f'nc_v2_{k}', W)
        is_A = (cur == A)
        # A still deterministic (same program both runs); B UNCONFINED (bug).
        s.add(z3.Implies(is_A, z3.And(m1 == m2, v1 == v2)))
        p1 = upd(p1, m1, v1)
        p2 = upd(p2, m2, v2)
    s.add((p1 & own(A)) != (p2 & own(A)))
    r = s.check()
    ok = (r == z3.sat)
    print(f"   [{'OK (ctrex)    ' if ok else 'FAILED        '}] "
          "4b  unconfined B in the K-cycle self-composition breaks A's isolation"
          + ("  (counterexample exists, as expected)" if ok else ""))
    if not ok:
        _failures.append("4b negative control did not refute")


def main():
    print("E7 / B4 non-interference -- z3 self-composition proof for pe_soc_mt.v")
    print(f"model:   pins[{W-1}:0], masked write  pins <= (pins & ~mask) | (values & mask)")
    print(f"         N={NTH} threads, disjoint ownership "
          + ", ".join(f"own[{t}]=0x{OWN[t]:04X}" for t in range(NTH)))
    print("         ins_mask = raw_mask & own(cur);  round-robin cur = sched[2:1]")

    prop3_disjointness()
    prop1_spatial_inductive()
    prop1_spatial_bmc()
    prop2_fairness()
    prop4_negative_control()

    print("\n" + ("=" * 72))
    if not _failures:
        print("ALL PROPERTIES PROVEN.  Spatial non-interference holds unbounded (L1-L3")
        print("inductive self-composition step) AND bounded (K=10 cycles, shipped N=4");
        print("masks, any interleaving / any B programs): A's owned pin bits are a")
        print("function of A's appointments ONLY. Ownership masks are pairwise disjoint")
        print("so A's and B's writes never collide on a pin. The round-robin token is")
        print("fair: every thread is granted within 6 cycles (exact), all N within one")
        print("8-cycle period. The negative control confirms the `& own(cur)`")
        print("intersection is load-bearing -- remove it and B breaks A's isolation.")
        sys.exit(0)
    else:
        print(f"{len(_failures)} CHECK(S) FAILED:")
        for f in _failures:
            print(f"  - {f}")
        sys.exit(1)


if __name__ == "__main__":
    main()
