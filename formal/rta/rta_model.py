#!/usr/bin/env python3
# ============================================================================
# FORMAL RESPONSE-TIME ANALYSIS (RTA) for the four-thread TEMPO engine.
#
# This is the ANALYTIC model (author intent #1): a closed-form worst-case
# response-time bound R_i per thread/protocol, in the classic real-time-systems
# style (Joseph & Pandya / Audsley response-time recurrence), ADAPTED to this
# machine's two distinctive features:
#
#   (1) issuance is a FREE-RUNNING round-robin TDM counter (src/pe_soc_mt*.v:
#       `sched <= sched+1; cur = sched[2:1]`). Each thread owns a fixed 2-cycle
#       slot every 8 cycles, PROGRAM-INDEPENDENTLY (proven: end_to_end_isolation_z3).
#       => there is NO demand-driven higher-priority interference term; the classic
#          sum  Sigma_{j in hp(i)} ceil(R/T_j)*C_j  is replaced by a STATIC,
#          time-triggered supply bound, so the fixed-point recurrence collapses to
#          a closed form (one step).
#
#   (2) the fire port. The single-port build serializes same-cycle due appointments
#       -> a BOUNDED blocking term QF=13 cycles (temporal_isolation_z3 / multicert).
#       The multi-apply build fires ALL due disjoint-mask heads the same cycle
#       -> the blocking term is EXACTLY ZERO (zero_jitter_multiapply_z3).
#
# RESPONSE-TIME MODEL.  For appointment k of thread i (cycles):
#
#     R_i(k) = J_rel  +  W_prod_i(k)  +  B_fire
#
#   J_rel       = release jitter = worst wait for the thread's TDM issue slot
#               = PERIOD - SLOT = 6 cycles   (<= the 8-cycle issue window; static).
#   W_prod_i(k) = own-program production latency: in the TDM engine a thread
#               completes ONE instruction per issue slot (CPI=2 clocks fits the
#               2-cycle slot), one slot per PERIOD, so producing the n = s_k - s_0
#               instructions between appointment 0 and k costs PERIOD * n cycles.
#               This is the schedcert A2 runway (e[k]=CPI*n), TDM-stretched by
#               PERIOD/CPI = 4. Feasibility (A2) is W_prod_i(k) <= deadline[k].
#   B_fire      = cross-thread fire blocking:  0 (multi-apply)  |  QF (single port).
#
# The thing the RTA delivers that is STRONGER than a bounded bound (Humphrey's
# move is a bounded RTA cross-checked by a separate RT library): for the
# multi-apply build B_fire is EXACTLY 0, so a feasible thread's appointment fires
# at EXACTLY its programmed deadline -- the response-time JITTER is exact-zero,
# not merely bounded.
#
# Pure Python; runs on system python3 (no deps). Cross-checked independently by
# rta_independent.py (periodic-resource recurrence) and by measured RTL
# (measure_multiapply_tb.v / measure_singleport_tb.v).  See README.md.
# ============================================================================

# ---- machine constants (as-built RTL) --------------------------------------
PERIOD = 8     # round-robin period: N * SLOT = 4 * 2
SLOT   = 2     # issue-token hold per thread (fetch+execute)
CPI    = 2     # clocks per instruction (two-phase fetch) -- schedcert model
N      = 4     # threads
QUOTA  = 3
DEPTH  = 16
POOL   = DEPTH - N * QUOTA            # = 4
QF     = (N - 1) * QUOTA + POOL       # = 13 cycles (temporal_isolation_z3)
J_REL  = PERIOD - SLOT                # = 6 cycles worst-case TDM release jitter

# ---- A2 trace: faithful re-encoding of test/schedcert + test/multicert ------
# Instruction = dict{op, operand, ctr_sel, is_cfg, target}. Semantics mirror
# schedcert.ml exactly: CPI clocks/instr; SET/SHIFT emit an appointment at `now`
# then advance now += delay; SETM emits at `now` (zero-delay); LOAD/SETC/BRNZ do
# not emit; BRNZ loops on its counter.
def LOAD(v):                 return dict(op='LOAD')
def SETC(c, n):              return dict(op='SETC', sel=c, n=n)
def SET(pin, delay, cfg=False): return dict(op='SET', delay=delay, cfg=cfg)
def SHIFT(pin, delay):       return dict(op='SHIFT', delay=delay)
def BRNZ(c, target):         return dict(op='BRNZ', sel=c, target=target)

def trace(prog, guard=1_000_000):
    pc = now = steps = 0
    ca = cb = 0
    emits = []
    g = 0
    while g < guard:
        g += 1
        if pc < 0 or pc >= len(prog):
            break
        i = prog[pc]
        steps += 1
        op = i['op']
        if op == 'LOAD':
            pc += 1
        elif op == 'SET' and i.get('cfg'):
            pc += 1
        elif op in ('SET', 'SHIFT'):
            emits.append((steps, now))
            now += i['delay']; pc += 1
        elif op == 'SETC':
            if i['sel'] == 1: cb = i['n']
            else:             ca = i['n']
            pc += 1
        elif op == 'BRNZ':
            c = cb if i['sel'] == 1 else ca
            if c == 0:
                pc += 1
            else:
                if i['sel'] == 1: cb = c - 1
                else:             ca = c - 1
                pc = i['target']
        else:
            pc += 1
    return emits

# ---- per-thread A2 feasibility + production latency in the TDM engine -------
def analyze_thread(prog):
    emits = trace(prog)
    if len(emits) < 2:
        return dict(n_emits=len(emits), a2_slack=None, worst_prod=0, feasible=True)
    s0, f0 = emits[0]
    worst_slack = None
    worst_prod = 0
    for (s, f) in emits[1:]:
        n = s - s0                       # instructions produced since appt 0
        w_prod = PERIOD * n              # concurrent (TDM) production latency, cycles
        deadline = f - f0                # ticks (=cycles) available
        slack = deadline - w_prod        # A2-concurrent slack
        if worst_slack is None or slack < worst_slack:
            worst_slack = slack
        if w_prod > worst_prod:
            worst_prod = w_prod          # (bounded horizon view)
    return dict(n_emits=len(emits), a2_slack=worst_slack,
                worst_prod=worst_prod, feasible=(worst_slack is None or worst_slack >= 0))

# ---- the response-time / jitter bound --------------------------------------
def fire_blocking(build):
    return 0 if build == 'multiapply' else QF

def jitter_cycles(build):
    """Cross-thread response-time JITTER = the fire-blocking term."""
    return fire_blocking(build)

# ---- representative 4-thread mix (identical programs to test/multicert) -----
PROGRAMS = {
    # Thread 0: UART-8N1 @115200  (bit ~8680 ns; half-bit sampling margin ~4340 ns)
    'UART-8N1 115200': [LOAD(0x55), SETC(0,7), SET(0,434), SHIFT(0,434), BRNZ(0,3), SET(0,434)],
    # Thread 1: SPI mode-0, clocked data/clk pulses
    'SPI mode-0':      [LOAD(0xB4), SETC(0,7), SHIFT(3,20), SET(4,20), SET(4,20), BRNZ(0,2)],
    # Thread 2: PWM pulse train (rising, hold W, falling, hold P-W), looped
    'PWM pulse-width': [LOAD(0), SET(5,1500), SET(5,18500), SETC(0,20), BRNZ(0,1)],
    # Thread 3: I2C-style clocked byte (SCL/SDA toggles)
    'I2C clocked':     [LOAD(0xA3), SETC(0,7), SHIFT(6,25), SET(7,25), SET(7,25), BRNZ(0,2)],
}
# declared per-protocol timing tolerances (ns) -- same as multicert's cfg()
TOL_NS = {'UART-8N1 115200': 4000, 'SPI mode-0': 1000, 'PWM pulse-width': 200, 'I2C clocked': 2500}

CLOCKS = [(50, 20), (40, 25)]   # (MHz, period_ns)

def report():
    print("=" * 78)
    print("FORMAL RESPONSE-TIME ANALYSIS (analytic closed form) -- TEMPO 4-thread engine")
    print("=" * 78)
    print(f"  constants: PERIOD={PERIOD}c SLOT={SLOT}c CPI={CPI} N={N}  ->  J_rel={J_REL}c")
    print(f"             fire blocking:  multi-apply B_fire=0c   single-port B_fire=QF={QF}c")
    print(f"  model:     R_i(k) = J_rel + W_prod_i(k) + B_fire ;  W_prod = PERIOD*(instrs)")
    print()

    # 1) per-thread feasibility + production runway (program-dependent, TDM-stretched)
    print("  [A] per-thread A2 feasibility (production runway in the TDM engine)")
    print(f"      {'protocol':<20} {'appts':>5} {'worst W_prod(c)':>15} {'A2 slack(c)':>12} {'feasible':>9}")
    print("      " + "-" * 66)
    thr = {}
    for name, prog in PROGRAMS.items():
        a = analyze_thread(prog); thr[name] = a
        slack = a['a2_slack']
        print(f"      {name:<20} {a['n_emits']:>5} {a['worst_prod']:>15} "
              f"{(slack if slack is not None else 0):>12} {str(a['feasible']):>9}")
    print()

    # 2) per-protocol response-time JITTER bound (the headline), both builds, both clocks
    for build in ('singleport', 'multiapply'):
        bf = fire_blocking(build)
        print(f"  [B] response-time jitter bound -- {build.upper()} build  (B_fire = {bf} cycles)")
        for mhz, pns in CLOCKS:
            jit_ns = bf * pns
            print(f"      @ {mhz} MHz (period {pns} ns):  cross-thread fire jitter = {bf}c = {jit_ns} ns")
            print(f"        {'protocol':<20} {'J_rel(ns)':>10} {'jitter(ns)':>11} {'tol(ns)':>8} {'verdict':>9}")
            print("        " + "-" * 62)
            for name in PROGRAMS:
                jrel_ns = J_REL * pns
                tol = TOL_NS[name]
                ok = thr[name]['feasible'] and jit_ns <= tol
                print(f"        {name:<20} {jrel_ns:>10} {jit_ns:>11} {tol:>8} "
                      f"{('ACCEPT' if ok else 'REJECT'):>9}")
            print()
    return thr

# expose the headline bounds for the cross-check harness
def jitter_ns_table():
    out = {}
    for build in ('singleport', 'multiapply'):
        for mhz, pns in CLOCKS:
            out[(build, mhz)] = fire_blocking(build) * pns
    return out

if __name__ == '__main__':
    report()
    print("  KEY RESULT: multi-apply build has B_fire = 0  =>  EXACT zero cross-thread")
    print("  response-time jitter (fires at the exact programmed deadline), where the")
    print("  single-port build can only guarantee a BOUNDED QF=13-cycle jitter. This is")
    print("  the exact-zero result that is strictly stronger than a bounded RTA.")
