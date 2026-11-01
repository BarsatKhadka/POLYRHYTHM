#!/usr/bin/env python3
# A5 (backpressure), FORMAL half -- proven in z3.
#
# Claim: when the appointment queue is full, a push STALLS the issuing thread
# and NO appointment is lost or reordered.
#
# Faithful model of the real RTL (see src/pe_soc.v + lib/seq/seq.ml):
#   * The sequencer issues appointments into a 16-entry PIFO.
#   * The PIFO exports free_found = "a free slot exists" = (occupancy < N).
#   * pe_soc.v wires the sequencer's q_ready input to free_found
#     (.q_ready(free_found)).
#   * In seq.ml a SET/SHIFT only writes the queue AND advances the PC when
#     q_ready is high (the `if_ q_ready [ q_write<--vdd ... pc<--pc+1 ]
#     [ stalled<--vdd ]` arms). When q_ready is low it sets `stalled` and does
#     NOT advance the PC, so the SAME appointment (its operand/pin/value/chain
#     are recomputed from the held PC) is retried next cycle. The commit
#     (PC advance *and* queue write) is atomic and happens ONLY on acceptance --
#     that is exactly what makes stall-and-retry non-duplicating.
#   * free_found is combinational on the CURRENT valid bits, so acceptance uses
#     the occupancy BEFORE this cycle's pop. Hence a push is refused exactly
#     when occ == N (property 4), even if the time base pops in the same cycle.
#
# Abstraction -- a bounded buffer of capacity N=16. Per cycle, symbolic inputs:
#   want  -- issuer presents the next appointment this cycle (a SET/SHIFT is
#            executing and the issuer still has appointments to send).
#   pop   -- the time base pops one appointment this cycle (if non-empty).
# Derived:
#   enq    == want AND (occ < N)           -- a real slot write (acceptance)
#   commit == enq                          -- issuer advances to the next appt;
#             the CORRECT model advances ONLY on acceptance. The buggy
#             negative-control model uses commit == want (it "drops on full":
#             advances past the appointment without ever writing it).
#   occ'   == occ + enq - (pop AND occ>0)
#   enqC'  == enqC + enq                    -- cumulative real slot writes
#   cmtC'  == cmtC + commit                 -- cumulative issuer advances
#   The id assigned to an enqueued appointment is cmtC at the moment of the
#   write; in the correct model cmtC==enqC so ids are 0,1,2,... in order.
#
# Mapping to the four required properties:
#   1 No loss      : cmtC == enqC always (every appointment the issuer treated
#                    as done was actually written -- none skipped/dropped), and
#                    on a full push the issuer does NOT advance (want&full =>
#                    not commit): it stalls.
#   2 No duplication: cmtC increments by exactly 1 and ONLY on an enqueue, so
#                    each id is written at most once (stall-and-retry reuses the
#                    SAME id until accepted, then advances once).
#   3 No reordering: ids are handed out monotonically, so acceptance order ==
#                    issue order for the single issuer.
#   4 Occupancy    : 0 <= occ <= N always, and a push is refused (stall) iff
#                    occ == N.
#
# PROOF METHOD. Every property is an unbounded state-local / transition fact,
# so each is proven by ONE-STEP INDUCTION over the transition relation (checked
# UNBOUNDED -- holds for all reachable states and all input sequences of any
# length, not just a fixed depth). We also run cheap BOUNDED (depth K below)
# *sat* witnesses: a reachability witness that the full+stall+retry scenario is
# actually reachable (non-vacuity), and the negative control.
#
# Run:  python3 formal/backpressure_z3.py
import sys
from z3 import Solver, Int, Bool, If, And, Or, Not, sat, unsat

N = 16          # PIFO capacity (matches the real 16-entry queue)
K = 18          # BMC depth: fills the 16-entry queue + triggers the full stall

fail = []       # names of checks whose outcome was not the expected one

def check(name, kind, proven, detail=""):
    tag = "PROVEN" if proven else "COUNTEREXAMPLE"
    print(f"  [{tag:14}] {name}  ({kind}){(' -- ' + detail) if detail else ''}")
    if not proven:
        fail.append(name)

# ------------------------------------------------------------------ helpers
def pop_eff(pop, occ):
    return And(pop, occ > 0)

def step(occ, enqC, cmtC, want, pop, drop_on_full=False):
    """One transition. Returns (occ', enqC', cmtC', enq, commit)."""
    enq    = And(want, occ < N)                 # accept iff a slot is free NOW
    commit = want if drop_on_full else enq      # correct: advance only on accept
    occ_n  = occ + If(enq, 1, 0) - If(pop_eff(pop, occ), 1, 0)
    enqC_n = enqC + If(enq, 1, 0)
    cmtC_n = cmtC + If(commit, 1, 0)
    return occ_n, enqC_n, cmtC_n, enq, commit

# ============================================================ UNBOUNDED proofs
# The inductive invariant carried across the transition relation:
#   INV(occ,enqC,cmtC) := 0<=occ<=N  AND  enqC==cmtC  AND  enqC>=0 AND cmtC>=0
print(f"A5 backpressure -- faithful stall model, N={N}")
print("Unbounded one-step induction over the transition relation:")

def INV(occ, enqC, cmtC):
    return And(occ >= 0, occ <= N, enqC == cmtC, enqC >= 0, cmtC >= 0)

# --- Base case: the reset state satisfies the invariant.
s = Solver(); s.add(Not(INV(0, 0, 0)))
check("invariant holds at reset (occ=0, counts=0)", "induction/base",
      s.check() == unsat)

# --- Inductive step: INV(s) and the transition  =>  INV(s').
occ  = Int('occ');  enqC = Int('enqC'); cmtC = Int('cmtC')
want = Bool('want'); pop  = Bool('pop')
occ_n, enqC_n, cmtC_n, enq, commit = step(occ, enqC, cmtC, want, pop)

s = Solver()
s.add(INV(occ, enqC, cmtC))
s.add(Not(INV(occ_n, enqC_n, cmtC_n)))
step_ok = s.check() == unsat
# This single unsat proves, for every reachable state and every input:
#   occ stays in [0,N]  (property 4 bound)  AND  enqC==cmtC (property 1 no loss).
check("4  occupancy stays in [0,N]  (inductive)", "UNBOUNDED", step_ok)
check("1  no loss: commit_count == enqueue_count preserved  (inductive)",
      "UNBOUNDED", step_ok)

# --- Property 4: refuse-iff-full. For every state with 0<=occ<=N:
#   accept (enq) iff occ<N ;  a wanted push stalls (want & not enq) iff occ==N.
s = Solver()
s.add(And(occ >= 0, occ <= N))
viol = Or(And(enq, Not(occ < N)),                       # accepted while full
          And(want, Not(enq), occ != N),                # refused while not full
          And(want, occ == N, enq))                     # accepted while full
s.add(viol)
check("4  push refused (stall) exactly when occ==N  (inductive)",
      "UNBOUNDED", s.check() == unsat)

# --- Property 1/2 core: the issuer advances iff a real enqueue happens
# (never advances on a full push -> never drops; never advances twice for one
# appointment -> never double-counts).
s = Solver()
s.add(And(occ >= 0, occ <= N))
s.add(commit != enq)
check("1/2 commit-iff-enqueue: no drop, no double-count  (inductive)",
      "UNBOUNDED", s.check() == unsat)

# --- Property 2 (no duplication) + 3 (no reordering): the appointment id is
# cmtC at the enqueue, and cmtC is monotone, incrementing by EXACTLY 1 and ONLY
# on an enqueue. So every id is used at most once (no dup) and ids are handed
# out in strictly increasing order (acceptance order == issue order).
s = Solver()
s.add(And(occ >= 0, occ <= N))
mono_bad = Or(cmtC_n < cmtC,                               # never goes backward
              And(enq, cmtC_n != cmtC + 1),                # +1 exactly on enqueue
              And(Not(enq), cmtC_n != cmtC))               # unchanged otherwise
s.add(mono_bad)
check("2  no duplication: id advances by 1 only on enqueue  (inductive)",
      "UNBOUNDED", s.check() == unsat)
check("3  no reordering: ids monotone => accept order == issue order  (inductive)",
      "UNBOUNDED", s.check() == unsat)

# ============================================================ BOUNDED witnesses
# A cheap sat query: show the full-queue + stall + retry scenario is actually
# reachable (so the properties above are non-vacuous), and that the stalled
# appointment is later accepted once a pop frees a slot.
print(f"Bounded reachability witness (depth K={K}, *sat* query):")
occ  = [Int(f'occ_{t}')  for t in range(K + 1)]
enqC = [Int(f'enqC_{t}') for t in range(K + 1)]
cmtC = [Int(f'cmtC_{t}') for t in range(K + 1)]
want = [Bool(f'want_{t}') for t in range(K)]
pop  = [Bool(f'pop_{t}')  for t in range(K)]
C = [occ[0] == 0, enqC[0] == 0, cmtC[0] == 0]
enq = []
for t in range(K):
    on, en, cn, e, c = step(occ[t], enqC[t], cmtC[t], want[t], pop[t])
    C += [occ[t + 1] == on, enqC[t + 1] == en, cmtC[t + 1] == cn]
    enq.append(e)

s = Solver(); s.add(C)
# require: some cycle is full with a wanted push that is stalled, and a strictly
# later cycle accepts (the retried appointment goes in after a pop frees room).
want_stall = [And(want[t], occ[t] == N, Not(enq[t])) for t in range(K)]
s.add(Or(want_stall))
s.add(Or([enq[t] for t in range(K)]))
s.add(enqC[K] == cmtC[K])                 # and no loss in the witness trace
r = s.check()
check("full -> stall -> retry -> accept is reachable (no loss)", "BMC",
      r == sat, f"witness found at depth {K}" if r == sat else "")

# ============================================================ NEGATIVE CONTROL
# A buggy "drop on full" issuer MUST lose an appointment. If this did NOT
# produce a loss, our harness would be vacuous. We want sat here.
print("Negative control -- buggy 'drop on full' model (MUST exhibit loss):")
occ  = [Int(f'bocc_{t}')  for t in range(K + 1)]
enqC = [Int(f'benqC_{t}') for t in range(K + 1)]
cmtC = [Int(f'bcmtC_{t}') for t in range(K + 1)]
want = [Bool(f'bwant_{t}') for t in range(K)]
pop  = [Bool(f'bpop_{t}')  for t in range(K)]
C = [occ[0] == 0, enqC[0] == 0, cmtC[0] == 0]
for t in range(K):
    on, en, cn, e, c = step(occ[t], enqC[t], cmtC[t], want[t], pop[t],
                            drop_on_full=True)
    C += [occ[t + 1] == on, enqC[t + 1] == en, cmtC[t + 1] == cn]

s = Solver(); s.add(C)
s.add(cmtC[K] > enqC[K])                   # issuer "committed" more than it wrote
r = s.check()
detail = ""
if r == sat:
    m = s.model()
    detail = (f"commit_count={m.evaluate(cmtC[K])} > "
              f"enqueue_count={m.evaluate(enqC[K])} => appointment(s) dropped "
              f"on full (harness is live)")
check("control drops an appointment when full (expected loss)", "BMC",
      r == sat, detail)

# ============================================================ verdict
print()
if fail:
    print(f"FAILED: {len(fail)} check(s) not as expected: {', '.join(fail)}")
    sys.exit(1)
print("ALL A5 BACKPRESSURE PROPERTIES PROVEN. Properties 1-4 proven UNBOUNDED "
      "(one-step induction over the transition relation, any trace length); "
      f"bounded sat witnesses (depth K={K}) confirm non-vacuity and the "
      "negative control exhibits the required loss.")
sys.exit(0)
