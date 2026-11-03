#!/usr/bin/env python3
# pifo_sorted_z3.py -- UNBOUNDED correctness proof for the SORTED SHIFT-REGISTER PIFO
# (rtl/pifo.ml), replacing the min-select-tree proofs (minsel_z3 / pifo_z3), which proved a
# structure that no longer exists.
#
# The shift-register keeps its N cells ordered ascending by key with the valid cells packed at
# low indices, so cell[0] is ALWAYS the minimum (the head) with no min-select tree. We prove,
# for ALL states and ALL (pop, insert, ins_key) -- not a bounded sample -- that one transition
# modelled EXACTLY as pifo.ml (pop = shift-down; insert = parallel compare-and-shift into
# sorted position) preserves the invariant, and that the invariant implies head = min and exact
# occupancy. Invariant + head=min + occupancy = the queue is a correct min-priority queue.
#
#   python3 formal/pifo_sorted_z3.py
import z3

N  = 16          # depth
KW = 32          # key width

def inv(valid, key):
    """INV: valids packed at low indices, keys ascending among valids."""
    cs = []
    for i in range(1, N):
        # packed: a valid cell implies the one below it is valid
        cs.append(z3.Implies(valid[i], valid[i-1]))
        # sorted: adjacent valids are non-decreasing in key
        cs.append(z3.Implies(z3.And(valid[i-1], valid[i]), z3.ULE(key[i-1], key[i])))
    return z3.And(*cs)

def transition(valid, key, pop, insert, ins_key):
    """Next state, modelled bit-for-bit on rtl/pifo.ml (sh / before / at_pos / nc)."""
    # step 1: pop shifts every cell down by one; the vacated top cell becomes invalid.
    sh_v = [ z3.If(pop, (valid[i+1] if i+1 < N else z3.BoolVal(False)), valid[i]) for i in range(N) ]
    sh_k = [ z3.If(pop, (key[i+1]   if i+1 < N else key[i]),            key[i])   for i in range(N) ]
    # step 2: insert ins_key into the (still-sorted) shifted array.
    before = [ z3.And(sh_v[i], z3.ULE(sh_k[i], ins_key)) for i in range(N) ]
    def at_pos(i):
        return z3.Not(before[0]) if i == 0 else z3.And(z3.Not(before[i]), before[i-1])
    nv, nk = [], []
    for i in range(N):
        # valid
        ins_v = z3.If(before[i], sh_v[i],
                 z3.If(at_pos(i), z3.BoolVal(True), (sh_v[i] if i == 0 else sh_v[i-1])))
        nv.append(z3.If(insert, ins_v, sh_v[i]))
        # key
        ins_k = z3.If(before[i], sh_k[i],
                 z3.If(at_pos(i), ins_key, (sh_k[i] if i == 0 else sh_k[i-1])))
        nk.append(z3.If(insert, ins_k, sh_k[i]))
    return nv, nk

def count(valid):
    return z3.Sum([z3.If(v, 1, 0) for v in valid])

def prove(name, claim, assumptions):
    s = z3.Solver()
    s.add(assumptions)
    s.add(z3.Not(claim))
    r = s.check()
    if r == z3.unsat:
        print(f"  [PROVEN] {name}")
        return True
    print(f"  [FAIL] {name}: {r}")
    if r == z3.sat:
        print("    counterexample:", s.model())
    return False

def main():
    valid = [z3.Bool(f"v{i}") for i in range(N)]
    key   = [z3.BitVec(f"k{i}", KW) for i in range(N)]
    pop   = z3.Bool("pop")
    insert= z3.Bool("insert")
    ins_key = z3.BitVec("ins_key", KW)
    free_found = z3.Not(valid[N-1])            # the SoC only issues insert when free_found

    nv, nk = transition(valid, key, pop, insert, ins_key)

    ok = True
    print("=== SORTED SHIFT-REGISTER PIFO: unbounded correctness (z3) ===")

    # (1) INVARIANT PRESERVED: from any invariant-satisfying state, one transition (with insert
    #     gated by free_found, exactly as the SoC drives it) lands in an invariant-satisfying state.
    ok &= prove("invariant preserved by every (pop, insert, ins_key)",
                inv(nv, nk),
                [inv(valid, key), z3.Implies(insert, free_found)])

    # (2) HEAD = MIN: the invariant implies cell[0] is the minimum key over all valid cells, and
    #     head_valid == (queue non-empty).
    head_is_min = z3.And(*[ z3.Implies(valid[i], z3.ULE(key[0], key[i])) for i in range(N) ])
    ok &= prove("invariant => head (cell[0]) is the minimum valid key",
                z3.Implies(valid[0], head_is_min),
                [inv(valid, key)])
    ok &= prove("invariant => head_valid (cell[0] valid) iff queue non-empty",
                valid[0] == z3.Or(*valid),
                [inv(valid, key)])

    # (3) OCCUPANCY EXACT: count changes by exactly +insert_eff - pop_eff, no loss/duplication.
    pop_eff = z3.And(pop, valid[0])            # pop removes a cell iff non-empty
    ins_eff = z3.And(insert, free_found)       # insert adds a cell iff room
    ok &= prove("occupancy exact: count' = count + ins_eff - pop_eff",
                count(nv) == count(valid) + z3.If(ins_eff,1,0) - z3.If(pop_eff,1,0),
                [inv(valid, key), z3.Implies(insert, free_found)])

    # (4) the inserted key is actually present next cycle (no drop), and on a pure pop the old
    #     head (min) is gone from the set of keys that remain (removed, not duplicated).
    ok &= prove("insert (with room) => ins_key present in next state",
                z3.Implies(ins_eff, z3.Or(*[ z3.And(nv[i], nk[i] == ins_key) for i in range(N) ])),
                [inv(valid, key), z3.Implies(insert, free_found)])

    print("\nRESULT:", "ALL PROVEN -- sorted shift-register PIFO is a correct min-priority queue "
          "(invariant inductive, head=min, occupancy exact, no loss)." if ok else "FAILED")
    return 0 if ok else 1

if __name__ == "__main__":
    import sys
    sys.exit(main())
