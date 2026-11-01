# Timely-delivery theorem (model level, explicit assumptions), in z3.
# This is the property the occupancy bound does NOT give: that the appointment
# due at each required instant is actually the one the time base fires -- i.e.
# required events -> deadlines -> pin actions.
#
# Model: N appointments; appointment k has absolute fire-time f[k] and is
# enqueued at cycle e[k]; the time base increments 1/cycle and fires the queue
# head (minimum fire-time among present, unfired appointments).
# Assumptions (explicit):
#   (A1) fire-times strictly increasing: f[0] < f[1] < ... (program order; each
#        SET/SHIFT advances `now` by a positive delta).  [environment/program]
#   (A2) schedulability / runway: e[k] <= f[k] -- every appointment is enqueued
#        no later than its own fire-time (the sequencer stays ahead; this is the
#        instr/bit <= cyc/bit + initial-fill condition).                 [producer]
# Theorem: for every k, at time t=f[k] the head's fire-time == f[k] AND
#          appointment k is present & unfired -> so appointment k's pin action
#          fires exactly at its deadline f[k].  (timely delivery)
from z3 import *
N, W = 8, 16
f = [BitVec(f'f{i}', W) for i in range(N)]
e = [BitVec(f'e{i}', W) for i in range(N)]
INF = BitVecVal((1 << W) - 1, W)

H = [ULT(f[i], f[i+1]) for i in range(N-1)] + [ULE(e[i], f[i]) for i in range(N)]

def min_head(t):
    # minimum fire-time among present (e[j]<=t) and unfired (f[j]>=t) appointments
    acc = INF
    for j in range(N):
        present_unfired = And(ULE(e[j], t), UGE(f[j], t))
        cand = If(present_unfired, f[j], INF)
        acc = If(ULT(cand, acc), cand, acc)
    return acc

all_ok = True
for k in range(N):
    t = f[k]
    present_unfired_k = And(ULE(e[k], t), UGE(f[k], t))   # trivially true, but assert it
    claim = And(min_head(t) == t, present_unfired_k)
    s = Solver(); s.add(And(H)); s.add(Not(claim))
    r = s.check()
    print(f"  k={k}: {'OK' if r==unsat else 'FAIL (counterexample)'}")
    all_ok = all_ok and (r == unsat)

print("z3 timely-delivery (model, under A1 strictly-increasing fire-times + A2 e[k]<=f[k]):",
      "PROVEN -- each required event's pin action fires at its deadline" if all_ok else "NOT proven")
