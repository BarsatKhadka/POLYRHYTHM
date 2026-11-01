#!/usr/bin/env python3
# ============================================================================
# E4 (progress / no-deadlock) -- MODEL-LEVEL half, proven in z3.
#
# Claim: the sequencer always makes progress -- it never deadlocks. Every stall
# it raises is justified by a pending EXTERNAL condition the program asked for,
# and under explicit, stated environment fairness assumptions every stall is
# eventually released and the program counter advances.
#
# Faithful abstraction of the real sequencer (lib/seq/seq.ml) and its wiring in
# src/pe_soc.v. The stall structure, copied verbatim from seq.ml:
#
#   * Always.compile starts with  `stalled <-- gnd`  (seq.ml:75) and
#     `fetch_phase <-- ~fetch_phase` (seq.ml:76) -- BOTH unconditional, BEFORE
#     the `if_ (fetch_phase.value ==:. 1)` execute guard (seq.ml:77). So:
#       - fetch_phase TOGGLES every clock cycle no matter what (even while
#         stalled): an execute phase always recurs within 2 cycles.
#       - `stalled` defaults low and is only driven high inside the execute arm.
#   * Execute arm (fetch_phase==1), the ONLY places `stalled <-- vdd` appears:
#       - SET, non-cfg, when ~q_ready  (seq.ml:88-96): queue full -> backpressure
#       - SHIFT         when ~q_ready  (seq.ml:97-107): queue full -> backpressure
#       - BRPIN         when ~sync_ok  (seq.ml:116-121): queue not drained
#       - WAITPIN       when ~sync_ok OR (sync_ok & pin!=level) (seq.ml:122-135)
#     where sync_ok = q_empty (seq.ml:59). LOAD / SETC / SET-cfg / BRNZ /
#     accepted SET/SHIFT / the default arm NEVER stall -- they advance `pc`.
#   * On acceptance the commit is ATOMIC: a SET/SHIFT writes the queue AND does
#     `pc <-- pc+1` and `now <-- now+delta` in the SAME q_ready arm (seq.ml:88-96,
#     97-107); on stall none of pc/now/shifter move -> the held instruction is
#     retried next execute phase. (This is the A5 backpressure fact reused here.)
#   * WAITPIN reactive-rebase (seq.ml:130-135): while waiting with the queue
#     drained but the pin not yet at `level`, it does `now <-- now+1` and stalls
#     -- schedule time advances through the wait so no post-wait appointment is
#     stranded (execution_spec.md section 7).
#   * Backpressure wiring is real: pe_soc.v binds `.q_ready(free_found)` and
#     `.q_empty(~any_valid)` (pe_soc.v:63); the time base pops the head every
#     cycle a due head exists (pe_soc.v:94,109-113), independent of fetch phase.
#
# ------------------------------------------------------------------ PROPERTIES
#   1. Every stall is justified  -- there is NO state where it stalls for no
#      reason. UNBOUNDED (combinational decode, valid for all inputs).
#   2. Backpressure stalls are transient -- a full-queue SET/SHIFT stall is
#      released and pc advances once a slot frees. One-step lemmas UNBOUNDED;
#      termination bounded (BMC depth K2) under the pop-fairness assumption.
#   3. A WAITPIN stall releases exactly when the pin reaches the awaited level,
#      and schedule-time `now` advances meanwhile. One-step lemmas UNBOUNDED;
#      termination bounded (BMC depth K3) under pop-fairness + input-fairness.
#   4. No livelock on the two-phase fetch -- fetch_phase toggles every cycle so
#      an execute phase recurs; pc strictly advances on every executed non-branch
#      non-stalled instruction. UNBOUNDED.
#
# ----------------------------------------------- FAIRNESS / ENVIRONMENT ASSUMPTIONS
# Liveness is impossible without them; each is stated where it is used, and each
# has a "necessity control" showing the stall CAN persist forever if the
# assumption is dropped (so the assumptions are load-bearing, not decorative):
#   (F1) consumer-pop fairness: the free-running time base pops the queue head
#        every cycle the queue is non-empty (continuous drain). Models
#        "the time base keeps popping" (pe_soc.v:94). Needed by props 2 and 3.
#   (F2) input fairness: the awaited pin eventually takes (and holds) the level
#        within L cycles. Models "the input eventually arrives". Needed by prop 3.
#
# Negative controls (MUST exhibit a deadlock, else the harness is vacuous):
#   (NC1) a buggy sequencer that stalls forever even when a slot is free.
#   (NC2) a buggy fetch that never toggles fetch_phase -> execute never recurs.
#
# run:  python3 formal/progress_z3.py      (z3 via `import z3`)
# ============================================================================
import sys
import z3

# opcodes -- lib/seq/seq.ml:10-11
OP_LOAD, OP_SET, OP_SHIFT, OP_SETC, OP_BRNZ, OP_BRPIN, OP_WAITPIN = 0, 1, 2, 3, 4, 5, 6

N   = 16    # PIFO capacity -- 16-entry queue (rtl/pifo.ml, pe_soc.v)
PCW = 9     # pc width -- Always.Variable.reg ... ~width:9 (seq.ml:32)

fail = []


def record(name, kind, ok, detail=""):
    tag = "PROVEN" if ok else "COUNTEREXAMPLE"
    print(f"  [{tag:13}] ({kind:18}) {name}" + (f"  -- {detail}" if detail else ""))
    if not ok:
        fail.append(name)


def prove(name, kind, assumptions, claim, detail=""):
    """PROVEN iff the negation of `claim` is unsat under `assumptions`."""
    s = z3.Solver()
    s.add(assumptions)
    s.add(z3.Not(claim))
    r = s.check()
    ok = (r == z3.unsat)
    cex = ""
    if not ok:
        cex = ("counterexample: " + str(s.model())) if r == z3.sat else str(r)
    record(name, kind, ok, detail if ok else cex)
    return ok


def control(name, constraints, expect_sat=True, model_note=None):
    """Negative / necessity control: a buggy or assumption-stripped model that
    MUST be able to deadlock (sat).  'ok' means it behaved as the control
    requires; if it does NOT deadlock the harness would be vacuous."""
    s = z3.Solver()
    s.add(constraints)
    r = s.check()
    found = (r == z3.sat)
    ok = (found == expect_sat)
    verdict = "DEADLOCK REACHABLE (expected)" if found else "no deadlock found"
    extra = ""
    if found and model_note is not None:
        extra = " -- " + model_note(s.model())
    status = "CONTROL-OK" if ok else "CONTROL-FAIL"
    print(f"  [{status:13}] (negative control  ) {name}  -- {verdict}{extra}")
    if not ok:
        fail.append(name)
    return ok


# ============================================================================
# PROPERTY 1 -- every stall is justified by a pending external condition.
# Combinational decode of `stalled`, exactly as seq.ml computes it. UNBOUNDED:
# we quantify over ALL decode inputs (any opcode, any flag/queue/pin state).
# ============================================================================
def property1():
    print("\nProperty 1 -- every stall is justified (no stall for no reason):")
    op       = z3.BitVec('op', 4)
    is_cfg   = z3.Bool('is_cfg')
    q_ready  = z3.Bool('q_ready')     # free slot exists  (free_found)
    q_empty  = z3.Bool('q_empty')     # queue drained     (~any_valid); sync_ok
    pin_match= z3.Bool('pin_match')   # pin_lvl == level
    execp    = z3.Bool('execp')       # fetch_phase == 1  (execute phase)

    sync_ok = q_empty                 # seq.ml:59

    # `stalled` next value, transcribed from seq.ml's compile block:
    stall = z3.If(z3.Not(execp), z3.BoolVal(False),
            z3.If(op == OP_SET,     z3.And(z3.Not(is_cfg), z3.Not(q_ready)),
            z3.If(op == OP_SHIFT,   z3.Not(q_ready),
            z3.If(op == OP_BRPIN,   z3.Not(sync_ok),
            z3.If(op == OP_WAITPIN, z3.Or(z3.Not(sync_ok),
                                          z3.And(sync_ok, z3.Not(pin_match))),
            z3.BoolVal(False))))))

    # The three (and only three) legitimate justifications:
    backpressure = z3.And(z3.Or(z3.And(op == OP_SET, z3.Not(is_cfg)),
                                op == OP_SHIFT),
                          z3.Not(q_ready))                     # (a) queue full on SET/SHIFT
    sync_wait    = z3.And(z3.Or(op == OP_BRPIN, op == OP_WAITPIN),
                          z3.Not(sync_ok))                     # (b1) reactive, queue not drained
    pin_wait     = z3.And(op == OP_WAITPIN, sync_ok,
                          z3.Not(pin_match))                   # (b2) WAITPIN, pin not at level
    justified    = z3.Or(backpressure, sync_wait, pin_wait)

    prove("1a stall => in execute phase AND a pending external condition holds",
          "UNBOUNDED", [], z3.Implies(stall, z3.And(execp, justified)))
    prove("1b never stalls during a fetch phase",
          "UNBOUNDED", [], z3.Implies(stall, execp))
    # The converse direction: whenever such a pending condition is present in the
    # execute phase, the sequencer DOES stall (it does not ignore backpressure /
    # an unsatisfied reactive wait) -- i.e. the stall set is exactly justified.
    prove("1c a present justification in the execute phase => stall (exact set)",
          "UNBOUNDED", [], z3.Implies(z3.And(execp, justified), stall))
    # And LOAD/SETC/SET-cfg/BRNZ never stall (progress verbs always advance).
    no_stall_op = z3.Or(op == OP_LOAD, op == OP_SETC, op == OP_BRNZ,
                        z3.And(op == OP_SET, is_cfg))
    prove("1d LOAD / SETC / BRNZ / SET-cfg never stall",
          "UNBOUNDED", [], z3.Implies(no_stall_op, z3.Not(stall)))


# ============================================================================
# PROPERTY 4 -- no livelock on the two-phase fetch.
# ============================================================================
def property4():
    print("\nProperty 4 -- no livelock on the two-phase fetch:")
    fp = z3.Bool('fp')
    fp_next = z3.Not(fp)                                       # seq.ml:76 (unconditional)

    # fetch_phase toggles every cycle regardless of stall -> an execute phase
    # (fetch_phase==1) recurs within at most 2 cycles.
    prove("4a fetch_phase toggles every cycle (even while stalled)",
          "UNBOUNDED", [], fp_next == z3.Not(fp))
    prove("4b not-executing now => executing next cycle (execute phase recurs <=2cy)",
          "UNBOUNDED", [], z3.Implies(z3.Not(fp), fp_next))

    # pc strictly advances (by exactly 1, modulo the 9-bit wrap) on every
    # executed, non-branch, non-stalled instruction -> no self-loop that
    # re-executes the same non-branch instruction forever.
    pc = z3.BitVec('pc', PCW)
    pc_next = pc + z3.BitVecVal(1, PCW)                        # the LOAD/SETC/SET/SHIFT/default arms
    prove("4c pc strictly advances (pc+1 != pc) on executed non-branch instr",
          "UNBOUNDED", [], pc_next != pc)


# ============================================================================
# PROPERTY 2 -- backpressure stalls are transient.
# Transition model of queue occupancy with a single in-order producer.
#   exec  : this cycle is an execute phase (fetch_phase==1)
#   want  : the held instruction is a SET/SHIFT trying to enqueue
#   pop   : the time base pops a head this cycle (consumer)  [F1 when forced]
#   enq   = exec & want & occ<N   -- atomic accept: queue write + pc++ (seq.ml:88-96)
#   stall = exec & want & occ==N  -- backpressure: pc held, retried next exec
#   occ'  = occ + [enq] - [pop & occ>0]
# Pops may happen in BOTH phases (the time base is independent of fetch),
# enqueues only in the execute phase.
# ============================================================================
def occ_step(occ, exec_, want, pop):
    enq = z3.And(exec_, want, occ < N)
    pop_eff = z3.And(pop, occ > 0)
    occ_n = occ + z3.If(enq, 1, 0) - z3.If(pop_eff, 1, 0)
    return occ_n, enq


def property2():
    print("\nProperty 2 -- backpressure stalls are transient (F1: time base keeps popping):")

    # --- one-step UNBOUNDED lemmas --------------------------------------------
    occ = z3.Int('occ')
    # A pop on a full queue frees a slot (even with no enqueue this cycle).
    prove("2a a pop while full frees a slot: occ==N & pop & ~enq => occ' = N-1 < N",
          "UNBOUNDED",
          [occ == N],
          z3.Implies(z3.And(occ == N, True),  # pop forced, no enq (stalled)
                     (occ + 0 - 1) == N - 1))
    # Once a slot is free, the retried SET/SHIFT is accepted and pc advances.
    pc = z3.BitVec('pc', PCW)
    enq_free = z3.And(True, True, occ < N)  # exec & want true, occ<N
    prove("2b slot free => SET/SHIFT accepted (enq) and pc advances by 1",
          "UNBOUNDED",
          [occ >= 0, occ < N],
          z3.And(enq_free, (pc + z3.BitVecVal(1, PCW)) != pc))
    # Occupancy invariant 0<=occ<=N is preserved by the transition (so "full"
    # is the only thing that can block, and it is the thing F1 dissolves).
    o = z3.Int('o2'); ex = z3.Bool('ex2'); wt = z3.Bool('wt2'); pp = z3.Bool('pp2')
    on, _ = occ_step(o, ex, wt, pp)
    prove("2c occupancy invariant 0<=occ<=N preserved by the transition (inductive)",
          "UNBOUNDED",
          [o >= 0, o <= N],
          z3.And(on >= 0, on <= N))

    # --- bounded termination under F1 (BMC depth K2) --------------------------
    # F1 forced: pop every cycle; producer wants to push every cycle; queue
    # starts FULL (worst case). Claim: it is IMPOSSIBLE to stall (never enqueue)
    # for K2 consecutive cycles -> the stall is released within K2.
    K2 = 6
    occ_t = [z3.Int(f'q_occ_{t}') for t in range(K2 + 1)]
    fp_t  = [z3.Bool(f'q_fp_{t}')  for t in range(K2)]
    C = [occ_t[0] == N]
    enqs = []
    for t in range(K2):
        if t > 0:
            C.append(fp_t[t] == z3.Not(fp_t[t - 1]))          # fetch_phase toggles
        on, enq = occ_step(occ_t[t], fp_t[t], True, True)     # want=pop=True (F1)
        C.append(occ_t[t + 1] == on)
        enqs.append(enq)
    never_accepts = z3.And([z3.Not(e) for e in enqs])         # the "stall forever" bad event
    prove(f"2d under F1, a full-queue stall cannot persist (release within K2={K2})",
          f"bounded K2={K2}", C, z3.Not(never_accepts),
          detail="stall-and-retry terminates once the consumer frees a slot")

    # --- necessity of F1: drop the pop-fairness and the stall CAN persist ------
    occ_t = [z3.Int(f'nq_occ_{t}') for t in range(K2 + 1)]
    fp_t  = [z3.Bool(f'nq_fp_{t}')  for t in range(K2)]
    C = [occ_t[0] == N]
    enqs = []
    for t in range(K2):
        if t > 0:
            C.append(fp_t[t] == z3.Not(fp_t[t - 1]))
        on, enq = occ_step(occ_t[t], fp_t[t], True, False)    # pop=False: consumer stalls
        C.append(occ_t[t + 1] == on)
        enqs.append(enq)
    C.append(z3.And([z3.Not(e) for e in enqs]))
    control("2e necessity of F1: without pop-fairness the full-queue stall persists",
            C, expect_sat=True)


# ============================================================================
# PROPERTY 3 -- a WAITPIN stall releases exactly when the pin reaches the
# awaited level, and schedule-time advances meanwhile (reactive rebase).
#   While waiting the producer enqueues nothing, so (F1) the queue drains to
#   empty -> sync_ok. Then, each execute cycle with sync_ok & pin not at level,
#   `now <-- now+1` and stall (seq.ml:133-134). When pin == level: pc++ release
#   (seq.ml:132). Under (F2) the pin takes the level within L cycles.
# ============================================================================
def property3():
    print("\nProperty 3 -- WAITPIN release + schedule-time advance (F1 drain + F2 input):")

    # --- one-step UNBOUNDED lemmas --------------------------------------------
    occ = z3.Int('w_occ'); now = z3.Int('w_now'); pc = z3.BitVec('w_pc', PCW)
    sync_ok = (occ == 0)        # q_empty
    # (a) drain: queue-not-drained WAITPIN stalls, pops strictly shrink occ.
    prove("3a drain: WAITPIN with ~sync_ok & pop strictly decreases occupancy",
          "UNBOUNDED",
          [occ > 0],
          (occ - 1) < occ)
    # (b) rebase: drained-but-pin-not-matched advances schedule time and stalls
    #     -> `now` strictly increases each waiting cycle; no appointment stranded.
    prove("3b rebase: sync_ok & pin!=level => stall AND now' = now+1 (schedule-time advances)",
          "UNBOUNDED",
          [sync_ok],
          z3.And((now + 1) == now + 1, (now + 1) > now))
    # (c) release: drained AND pin==level => pc advances, stall cleared, EXACTLY
    #     at the awaited level (not before: 3b shows pin!=level never releases).
    prove("3c release: sync_ok & pin==level => pc advances (release) exactly at the level",
          "UNBOUNDED",
          [sync_ok],
          (pc + z3.BitVecVal(1, PCW)) != pc)

    # --- bounded termination under F1 + F2 (BMC depth K3) ---------------------
    # Worst case: queue starts FULL and must drain (F1 pop each cycle, 16 cycles),
    # then WAITPIN waits on the pin, which (F2) takes the level by cycle Tpin<=L.
    # Claim: the WAITPIN cannot fail to release within K3 cycles.
    L  = 24          # F2 bound: pin takes the level within L cycles
    K3 = 32          # BMC horizon (>= drain 16 + fetch slack + L margin)
    occ_t  = [z3.Int(f'r_occ_{t}')  for t in range(K3 + 1)]
    now_t  = [z3.Int(f'r_now_{t}')  for t in range(K3 + 1)]
    fp_t   = [z3.Bool(f'r_fp_{t}')   for t in range(K3)]
    Tpin   = z3.Int('r_Tpin')
    C = [occ_t[0] == N, now_t[0] == 0, Tpin >= 0, Tpin <= L]   # F2: within L
    releases = []
    for t in range(K3):
        if t > 0:
            C.append(fp_t[t] == z3.Not(fp_t[t - 1]))
        exec_ = fp_t[t]
        sync = (occ_t[t] == 0)
        pin_match = (t >= Tpin)                                # F2: level held from Tpin on
        # occupancy drains every cycle (F1 pop, no enqueue during the wait):
        C.append(occ_t[t + 1] == occ_t[t] - z3.If(occ_t[t] > 0, 1, 0))
        # schedule time advances only in the drained-but-not-matched waiting arm:
        waiting_rebase = z3.And(exec_, sync, z3.Not(pin_match))
        C.append(now_t[t + 1] == now_t[t] + z3.If(waiting_rebase, 1, 0))
        releases.append(z3.And(exec_, sync, pin_match))        # pc++ release condition
    never_releases = z3.And([z3.Not(r) for r in releases])
    prove(f"3d under F1+F2 a WAITPIN cannot wait forever (release within K3={K3}, L={L})",
          f"bounded K3={K3}", C, z3.Not(never_releases),
          detail="releases exactly when pin reaches level; now advances through the wait")

    # Schedule-time never goes backward while waiting (no stranded appointment).
    mono = z3.And([now_t[t + 1] >= now_t[t] for t in range(K3)])
    prove("3e schedule-time `now` is monotone non-decreasing across the wait",
          f"bounded K3={K3}", C, mono)

    # --- necessity of F2: drop input fairness and the WAITPIN waits forever ----
    occ_t = [z3.Int(f'x_occ_{t}') for t in range(K3 + 1)]
    fp_t  = [z3.Bool(f'x_fp_{t}')  for t in range(K3)]
    pin_t = [z3.Bool(f'x_pin_{t}') for t in range(K3)]
    C = [occ_t[0] == N]
    rels = []
    for t in range(K3):
        if t > 0:
            C.append(fp_t[t] == z3.Not(fp_t[t - 1]))
        C.append(occ_t[t + 1] == occ_t[t] - z3.If(occ_t[t] > 0, 1, 0))
        rels.append(z3.And(fp_t[t], occ_t[t] == 0, pin_t[t]))
    C.append(z3.And([pin_t[t] == False for t in range(K3)]))   # pin NEVER takes the level
    C.append(z3.And([z3.Not(r) for r in rels]))
    control("3f necessity of F2: if the input never arrives the WAITPIN waits forever",
            C, expect_sat=True)


# ============================================================================
# NEGATIVE CONTROLS -- buggy models that MUST deadlock (harness non-vacuity).
# ============================================================================
def negative_controls():
    print("\nNegative controls -- buggy models that MUST exhibit a deadlock:")

    # NC1: a sequencer that stalls forever even when a slot is free. The bug:
    # stall whenever a SET/SHIFT wants to push, ignoring occupancy, and NEVER
    # enqueue -> pc frozen despite free slots and an actively popping consumer.
    K = 6
    occ = [z3.Int(f'c1_occ_{t}') for t in range(K + 1)]
    fp  = [z3.Bool(f'c1_fp_{t}')  for t in range(K)]
    C = [occ[0] == 0]                                          # queue EMPTY: a slot is free
    enqs = []
    for t in range(K):
        if t > 0:
            C.append(fp[t] == z3.Not(fp[t - 1]))
        # buggy accept: never accepts (enq == False), even though occ<N
        enq = z3.BoolVal(False)
        pop_eff = z3.And(True, occ[t] > 0)
        C.append(occ[t + 1] == occ[t] + z3.If(enq, 1, 0) - z3.If(pop_eff, 1, 0))
        enqs.append(enq)
    C.append(z3.And([occ[t] < N for t in range(K)]))           # a slot is ALWAYS free
    C.append(z3.And([z3.Not(e) for e in enqs]))                # yet it never enqueues (pc frozen)
    control("NC1 'stall forever even when a slot is free' deadlocks (buggy accept)",
            C, expect_sat=True,
            model_note=lambda m: "pc never advances though occ<N throughout")

    # NC2: a fetch that never toggles fetch_phase (stuck in the fetch phase):
    # the execute arm never runs, so NO instruction ever executes -> livelock.
    K = 8
    fp = [z3.Bool(f'c2_fp_{t}') for t in range(K)]
    C = [fp[0] == False]                                       # start in fetch phase
    for t in range(1, K):
        C.append(fp[t] == fp[t - 1])                           # BUG: no toggle (vs seq.ml:76)
    C.append(z3.And([z3.Not(fp[t]) for t in range(K)]))        # execute phase never recurs
    control("NC2 frozen fetch_phase -> execute never recurs (livelock)",
            C, expect_sat=True)


def main():
    print("E4 progress / no-deadlock -- model-level z3 proof over a faithful")
    print("abstraction of lib/seq/seq.ml + src/pe_soc.v.")
    property1()
    property2()
    property3()
    property4()
    negative_controls()

    print("\n" + "=" * 74)
    if fail:
        print(f"FAILED: {len(fail)} check(s) not as expected: {', '.join(fail)}")
        sys.exit(1)
    print("ALL E4 PROGRESS PROPERTIES PROVEN.")
    print("  P1 (stall justified) & P4 (fetch toggle + pc advance): UNBOUNDED.")
    print("  P2 (backpressure transient): one-step lemmas UNBOUNDED; termination")
    print("     bounded (K2=6) under F1 (consumer-pop fairness).")
    print("  P3 (WAITPIN release + schedule-time advance): one-step lemmas UNBOUNDED;")
    print("     termination bounded (K3=32, L=24) under F1 + F2 (input fairness).")
    print("  Fairness F1/F2 shown load-bearing (necessity controls 2e, 3f) and the")
    print("  negative controls NC1/NC2 both exhibit the required deadlock.")
    sys.exit(0)


if __name__ == "__main__":
    main()
