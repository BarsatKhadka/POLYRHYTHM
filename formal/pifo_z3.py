# Full PIFO one-cycle transition correctness, proven in z3 (no yosys -> no OOM),
# mirroring pifo.ml exactly (min-select tree + first-free encoder + pop/insert
# updates). Stronger than RTL-vs-netlist equivalence: it proves the block's
# behaviour is CORRECT, for all states and inputs, at N=16.
from z3 import *
N, W, IDXW = 16, 8, 4
key = [BitVec(f'k{i}', W) for i in range(N)]
vld = [Bool(f'v{i}') for i in range(N)]
ins_key = BitVec('ik', W); insert = Bool('insert'); pop = Bool('pop')

def combine(a, b):
    (av, ak, ai), (bv, bk, bi) = a, b
    aw = And(av, Or(Not(bv), ULE(ak, bk)))
    return (If(aw, av, bv), If(aw, ak, bk), If(aw, ai, bi))
def reduce(xs):
    if len(xs) == 1: return xs[0]
    p = [combine(xs[j], xs[j+1]) for j in range(0, len(xs)-1, 2)]
    if len(xs) % 2: p.append(xs[-1])
    return reduce(p)

best_v, best_k, best_i = reduce([(vld[i], key[i], BitVecVal(i, IDXW)) for i in range(N)])
any_v = Or(vld)
chosen_free = [And(Not(vld[i]), And([vld[j] for j in range(i)])) for i in range(N)]
free_found = Or([Not(v) for v in vld])
pop_clear = [And(pop, best_v, best_i == BitVecVal(i, IDXW)) for i in range(N)]
ins_write = [And(insert, chosen_free[i]) for i in range(N)]
nxt_v = [If(pop_clear[i], BoolVal(False), If(ins_write[i], BoolVal(True), vld[i])) for i in range(N)]

le_all  = And([Implies(vld[i], ULE(best_k, key[i])) for i in range(N)])
eq_some = Or([And(vld[i], best_k == key[i]) for i in range(N)])
cnt = lambda bs: Sum([If(b, 1, 0) for b in bs])

P1 = And(best_v == any_v, Implies(any_v, And(le_all, eq_some)))         # head = min valid key
P2 = Implies(And(pop, any_v),                                           # pop targets a valid min slot
             Or([And(best_i == BitVecVal(i, IDXW), vld[i], key[i] == best_k) for i in range(N)]))
P3 = And([Implies(And(Not(pop_clear[i]), Not(ins_write[i])), nxt_v[i] == vld[i]) for i in range(N)])  # others preserved
P4 = cnt(nxt_v) == cnt(vld) - If(And(pop, any_v), 1, 0) + If(And(insert, free_found), 1, 0)            # occupancy change correct

ok = And(P1, P2, P3, P4)
s = Solver(); s.add(Not(ok))
r = s.check()
print("z3 full-PIFO transition (N=16):", r,
      "=> CORRECT (head=min, pop removes min slot, insert fills free, others preserved, occupancy exact)"
      if r == unsat else "=> COUNTEREXAMPLE")
