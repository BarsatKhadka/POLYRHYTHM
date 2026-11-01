# Independent formal proof (z3 Python API, no yosys -> no OOM) that the PIFO
# min-select returns the minimum valid key for ALL inputs, at the real N=16,
# W=16. Mirrors pifo.ml's combine/tree-reduce exactly. A second tool + encoding
# cross-checking the minisat/yosys proof -- the practical substitute for a
# verified LRAT checker (cake_lpr), which isn't buildable here.
from z3 import *
N, W = 16, 16
keys  = [BitVec(f'k{i}', W) for i in range(N)]
valid = [Bool(f'v{i}') for i in range(N)]

def combine(a, b):                      # identical to pifo.ml's combine
    (av, ak), (bv, bk) = a, b
    a_wins = And(av, Or(Not(bv), ULE(ak, bk)))
    return (If(a_wins, av, bv), If(a_wins, ak, bk))

def reduce(xs):                         # balanced tree, like pifo.ml
    if len(xs) == 1: return xs[0]
    pairs = [combine(xs[j], xs[j+1]) for j in range(0, len(xs)-1, 2)]
    if len(xs) % 2 == 1: pairs.append(xs[-1])
    return reduce(pairs)

best_valid, best_key = reduce([(valid[i], keys[i]) for i in range(N)])
any_valid = Or(valid)
le_all  = And([Implies(valid[i], ULE(best_key, keys[i])) for i in range(N)])
eq_some = Or([And(valid[i], best_key == keys[i]) for i in range(N)])
ok = And(best_valid == any_valid, Implies(any_valid, And(le_all, eq_some)))

s = Solver(); s.add(Not(ok))
r = s.check()
print("z3:", r, "=> min-select is", "CORRECT for all inputs (N=16, W=16)" if r == unsat else "WRONG (counterexample found)")
