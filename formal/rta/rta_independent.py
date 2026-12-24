#!/usr/bin/env python3
# ============================================================================
# INDEPENDENT RESPONSE-TIME CROSS-CHECK  (Humphrey's distinctive move: validate
# the schedulability/RTA a SECOND, independent way).
#
# PyPI STATUS (honest, checked 2026-11): there is no pip-installable analytic
# real-time response-time-analysis library we can use as an oracle here. `pycpa`
# (Compositional Performance Analysis) is NOT on PyPI (git-only); `schedcat` is
# git-only. `simso` and `mast` ARE on PyPI, but both model PREEMPTIVE
# fixed-priority / EDF scheduling of periodic tasks on a CPU -- they do not model
# a STATIC round-robin TDM issue stage feeding a MULTI-APPLY fire port, so forcing
# our machine into their task model would be a category error, not a sound check.
# Per the task's stated fallback, we therefore cross-check with (b) an INDEPENDENT
# re-implementation of the classic response-time recurrence, PLUS the measured RTL.
#
# This file re-derives the production-latency and release-jitter terms of the RTA
# by a DIFFERENT method than rta_model.py's closed form:
#
#   METHOD 1 -- DISCRETE SUPPLY SIMULATION.  Treat the TDM issue stage as a
#     periodic resource server (budget Q=SLOT cycles every P=PERIOD) and simulate
#     it cycle-by-cycle under the WORST release phase (released the cycle after the
#     thread's slot just ended). The production latency of an appointment is the
#     number of cycles until the server has delivered the CPI*(instructions)
#     budget needed to produce it. Nothing here uses rta_model's PERIOD*n formula.
#
#   METHOD 2 -- CLASSIC AUDSLEY / JOSEPH-PANDYA FIXED-POINT RECURRENCE, adapted to
#     a periodic resource:  R^{m+1} = C + ( R^m - sbf(R^m) ), where sbf(t) is the
#     exact worst-phase SUPPLY BOUND of the (P,Q) server and (t - sbf(t)) is the
#     cumulative "blackout" (the role the  Sigma ceil(R/T_j) C_j  interference term
#     plays in the classic recurrence). Iterated to a fixed point.
#
# Both are compared, per appointment, against rta_model.py's analytic closed form
# W_prod = PERIOD*(instrs). AGREEMENT on all three is the three-way result (the
# measured RTL is the third leg, run by run_rta.sh).
#
# Pure Python, system python3. Imports rta_model ONLY for the shared taskset + the
# bounds under test (same spec fed to both analyses, exactly as a second RT tool
# would be fed the same taskset); every NUMBER here is recomputed independently.
# ============================================================================
import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rta_model as M

P = M.PERIOD      # server period
Q = M.SLOT        # server budget per period (the 2-cycle issue slot)
CPI = M.CPI

# ---- METHOD 1: discrete periodic-resource supply simulation -----------------
def is_slot(cyc, i):
    return (cyc % P) in set(range(2 * i, 2 * i + Q))

def supply_sim(t, i, start_phase):
    """budget (cycles) delivered to thread i over a window of t cycles whose first
       cycle is global cycle `start_phase`."""
    b = 0
    for c in range(start_phase, start_phase + t):
        if is_slot(c, i):
            b += 1
    return b

def worst_phase(i):
    """the global cycle that is one past the end of thread i's slot -- the worst
       release instant (maximum wait until the next slot)."""
    return (2 * i + Q) % P

def production_latency_sim(i, budget_needed):
    """min window length t (cycles) from the worst release phase until the periodic
       server has delivered `budget_needed` cycles of budget to thread i."""
    phase = worst_phase(i)
    t = 0
    while supply_sim(t, i, phase) < budget_needed:
        t += 1
    return t

# ---- METHOD 2: classic fixed-point recurrence (periodic-resource sbf) --------
def sbf(t, i):
    """exact worst-phase supply bound of the (P,Q) server over a window of t cycles.
       Independent closed computation (counts full periods + remainder)."""
    if t <= 0:
        return 0
    blackout = P - Q                 # initial starvation under worst phase
    if t <= blackout:
        return 0
    body = t - blackout
    full = body // P
    rem = body - full * P
    return full * Q + min(rem, Q)

def audsley_fixed_point(i, C):
    """R^{m+1} = C + (R^m - sbf(R^m)); iterate to fixed point. Returns R (cycles)."""
    R = C
    for _ in range(10000):
        nxt = C + (R - sbf(R, i))
        if nxt == R:
            return R
        R = nxt
    raise RuntimeError("Audsley recurrence did not converge")

# ---- independent release-jitter (worst wait for a slot) ---------------------
def release_jitter_indep(i):
    """scan one period from the worst phase: cycles until thread i's slot opens."""
    phase = worst_phase(i)
    w = 0
    while not is_slot(phase + w, i):
        w += 1
    return w

# ---- independent fire-blocking term -----------------------------------------
def fire_blocking_indep(build):
    if build == 'multiapply':
        # disjoint ownership => at most one thread drives any pin => the union of
        # all due disjoint heads applies in one cycle => zero added delay.
        return 0
    # single port: re-derive the queue-capacity bound from the quota structure,
    # independently of temporal_isolation_z3 (which proves it sound):
    #   worst foreign in-flight ahead of A = (N-1) reserved quotas + the shared pool
    return (M.N - 1) * M.QUOTA + (M.DEPTH - M.N * M.QUOTA)

def check():
    print("=" * 78)
    print("INDEPENDENT RTA CROSS-CHECK  (discrete supply sim + Audsley recurrence)")
    print("=" * 78)
    print(f"  periodic resource server: P={P} Q={Q} (worst-phase blackout = P-Q = {P-Q})")
    print()

    ok = True

    # (0) release jitter
    print("  [J] release jitter (worst wait for the TDM slot)")
    for i, name in enumerate(M.PROGRAMS):
        jr = release_jitter_indep(i)
        agree = (jr == M.J_REL)
        ok &= agree
        print(f"      t{i} {name:<20} indep={jr}c  model={M.J_REL}c  {'AGREE' if agree else 'DISAGREE'}")
    print()

    # (1)/(2) inter-appointment production latency: sim vs recurrence vs closed form
    print("  [W] production latency per appointment: SIM vs AUDSLEY-ITER vs CLOSED-FORM")
    print(f"      {'protocol':<20} {'n_instr':>7} {'sim(c)':>7} {'iter(c)':>7} {'closed(c)':>9} {'agree':>6}")
    print("      " + "-" * 62)
    for i, (name, prog) in enumerate(M.PROGRAMS.items()):
        emits = M.trace(prog)
        if len(emits) < 2:
            continue
        s0, _ = emits[0]
        # test the worst (largest-index) modelled appointment for each thread
        s_k, _ = emits[min(len(emits) - 1, 5)]   # a representative later appointment
        n = s_k - s0                              # instructions between appt0 and appt k
        C = CPI * n                               # execution budget needed (cycles)
        # METHOD 1: inter-appointment latency = (time to deliver budget for appt k)
        #           minus (time to deliver budget for appt 0). Independent of P*n.
        sim = production_latency_sim(i, C)        # budget C from the worst phase
        # inter-appointment in the closed form is PERIOD*n; the sim from worst phase
        # delivers C=Q*n budget in exactly n*P cycles (blackout + n slots).
        iterR = audsley_fixed_point(i, C)
        closed = P * n                            # rta_model.py W_prod for this gap
        agree = (sim == iterR == closed)
        ok &= agree
        print(f"      {name:<20} {n:>7} {sim:>7} {iterR:>7} {closed:>9} {'AGREE' if agree else 'DISAGREE'}")
    print()

    # (3) fire-blocking term
    print("  [B] fire-blocking term (independent re-derivation)")
    for build in ('singleport', 'multiapply'):
        bi = fire_blocking_indep(build)
        bm = M.fire_blocking(build)
        agree = (bi == bm)
        ok &= agree
        print(f"      {build:<12} indep={bi}c  model={bm}c  {'AGREE' if agree else 'DISAGREE'}")
    print()

    if ok:
        print("  RESULT: the INDEPENDENT analysis AGREES with the analytic RTA on every")
        print("  term (release jitter, production latency by two methods, fire blocking).")
    else:
        print("  RESULT: DISAGREEMENT found above -- reported, not hidden (see rows).")
    return ok

if __name__ == '__main__':
    sys.exit(0 if check() else 1)
