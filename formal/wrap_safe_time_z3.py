#!/usr/bin/env python3
# ============================================================================
# A1 (wrap-safe time) -- FORMAL half.
#
# PE-Chip fires an appointment when the free-running time base `now` reaches an
# appointment's `deadline`.  The RTL today does a plain UNSIGNED compare on a
# W=16 bit counter:
#
#       src/pe_soc.v :  wire fire = started & head_valid & (tb >= head_key);
#
# That is correct only until `tb` wraps (~65 k ticks, ~1.31 ms @ 50 MHz).  The
# first wrap makes `tb` numerically smaller than a still-future `head_key`, so
# `tb >= head_key` reads false forever (or fires a brand-new appointment early):
# a sustained run or a long servo frame strands a deadline.
#
# The fix is RFC-1982 serial-number arithmetic.  Within a bounded scheduling
# horizon of at most HALF the counter range, "deadline has arrived / passed" is
# decided by the SIGN of the W-bit difference (now - deadline), interpreted in
# two's complement.  This stays correct across wrap.
#
#   PROVEN RULE :  fire  ==  ( (now - deadline)[W-1] == 0 )
#                        ==  ( signed_W(now - deadline) >= 0 )
#
#   HORIZON     :  measured against an idealized UNBOUNDED clock, the true
#                  offset  td = now_ideal - deadline_ideal  satisfies
#                        -H  <=  td  <=  P
#                  with forward look-ahead  H = 2^(W-1)  (deadline at most
#                  2^(W-1) ticks ahead) and overdue slack  P = 2^(W-1)-1.
#                  Equivalently: every live deadline sits in the half-range
#                  window of `now`.  This is exactly RFC-1982's "serial numbers
#                  must stay within 2^(W-1) of each other" condition.
#
# We model `now` as a W-bit bitvector that advances by 1 each tick, but we do
# NOT simulate ticks: we reason about an ARBITRARY symbolic `now` (so it may sit
# anywhere, including straddling a wrap boundary) and an arbitrary ideal offset
# `td` constrained only by the horizon.  The W-bit subtraction the hardware
# performs is modelled exactly as  Int2BV(td, W)  = td mod 2^W  -- the two's
# complement wrap is the whole point.
#
# For each width we PROVE (unsat of the negation) the three A1 properties and,
# as a bonus, that the horizon bound H is TIGHT (relaxing it by one tick breaks
# the rule).  Prints PROVEN per property per width; exits non-zero on any miss.
#
#   run:  python3 formal/wrap_safe_time_z3.py
# ============================================================================
import sys
import z3

WIDTHS = [16, 32]          # prove for the current 16-bit counter and the 32-bit adopt target


def sign_bit_clear(diff, W):
    """The serial-number fire predicate: top bit of (now-deadline) is 0."""
    return z3.Extract(W - 1, W - 1, diff) == z3.BitVecVal(0, 1)


def prove(name, assumptions, claim):
    """PROVEN iff the negation of `claim` is unsat under `assumptions`."""
    s = z3.Solver()
    s.add(assumptions)
    s.add(z3.Not(claim))
    r = s.check()
    ok = (r == z3.unsat)
    print(f"      [{'PROVEN ' if ok else 'FAILED '}] {name}")
    if not ok and r == z3.sat:
        print(f"                counterexample: {s.model()}")
    return ok


def expect_counterexample(name, assumptions, claim):
    """Sanity/tightness: the claim SHOULD be refutable (sat negation)."""
    s = z3.Solver()
    s.add(assumptions)
    s.add(z3.Not(claim))
    r = s.check()
    ok = (r == z3.sat)
    print(f"      [{'OK     ' if ok else 'FAILED '}] {name}"
          + (" (counterexample exists, as expected)" if ok else ""))
    return ok


def run_width(W):
    print(f"\n=== width W = {W}  (counter range 2^{W} = {1 << W} ticks) ===")
    H = 1 << (W - 1)          # forward look-ahead horizon  = 2^(W-1)
    P = (1 << (W - 1)) - 1    # max overdue slack           = 2^(W-1)-1
    print(f"    horizon: deadline at most H = 2^{W-1} = {H} ticks ahead;"
          f" overdue at most P = {P} ticks")

    # --- ideal (unbounded) model -------------------------------------------
    #  td = now_ideal - deadline_ideal   (the TRUE signed offset)
    #       td >= 0  <=>  ideal clock has reached/passed the deadline  (fire)
    td = z3.Int('td')
    horizon = z3.And(td >= -H, td <= P)          # live-appointment horizon (A1 assumption)

    # --- what the W-bit hardware actually computes -------------------------
    #  now is an ARBITRARY W-bit value (symbolic -> may sit anywhere incl. wrap)
    #  diff = now - deadline  (mod 2^W)  = Int2BV(td, W)   (two's complement wrap)
    now = z3.BitVec('now', W)
    diff = z3.Int2BV(td, W)                       # = td mod 2^W  == hardware (now-deadline)
    deadline = now - diff                         # concrete wrapped deadline value

    fire_hw = sign_bit_clear(diff, W)             # RFC-1982 serial rule
    fire_ideal = (td >= 0)                        # idealized unbounded reference

    results = []

    # ---- Property 1: SOUNDNESS -- never early, never late -----------------
    # never-early: if the rule fires, the ideal clock really has reached deadline
    results.append(prove("P1a soundness: never fires EARLY  (fire_hw -> td >= 0)",
                         horizon, z3.Implies(fire_hw, td >= 0)))
    # never-late: the instant the ideal clock reaches deadline, the rule fires
    results.append(prove("P1b soundness: never fires LATE   (td >= 0 -> fire_hw)",
                         horizon, z3.Implies(td >= 0, fire_hw)))
    # fires at EXACTLY the tick now_ideal == deadline_ideal
    results.append(prove("P1c soundness: fires at the exact tick (td == 0 -> fire_hw)",
                         horizon, z3.Implies(td == 0, fire_hw)))
    results.append(prove("P1d soundness: silent one tick early (td == -1 -> NOT fire_hw)",
                         horizon, z3.Implies(td == -1, z3.Not(fire_hw))))

    # ---- Property 2: no missed / stranded deadline ACROSS WRAP ------------
    # There is NO (now, deadline) in the horizon where ideal and modular disagree,
    # even though `now` is free to sit anywhere -- including where the W-bit
    # counter has wrapped relative to the deadline (now numerically < deadline
    # yet the deadline is in the past, or vice versa).
    results.append(prove("P2  no stranded deadline across wrap (fire_hw <-> fire_ideal)",
                         horizon, fire_hw == fire_ideal))

    # ---- Property 3: horizon bound is TIGHT (necessity of H = 2^(W-1)) ----
    # Relax the look-ahead by a single tick (deadline 2^(W-1)+1 ahead) and the
    # equivalence must BREAK: the aliased difference flips the sign bit and the
    # rule fires a far-future appointment early.  This pins H exactly.
    horizon_relaxed = z3.And(td >= -H - 1, td <= P)
    results.append(expect_counterexample(
        "P3  bound is tight: relaxing H by 1 tick breaks the rule",
        horizon_relaxed, fire_hw == fire_ideal))

    # ---- concrete wrap witness (illustration, not a proof) ----------------
    # Show a real wrapped pair: now small, deadline near top-of-range, deadline
    # already PASSED -- plain `now >= deadline` would wrongly say "not yet".
    s = z3.Solver()
    s.add(horizon, td == 5, now == 3)             # deadline = 3 - 5 = -2 mod 2^W (top of range)
    if s.check() == z3.sat:
        m = s.model()
        n = m[now].as_long()
        d = (n - 5) % (1 << W)
        print(f"    wrap witness: now=0x{n:0{W//4}X}  deadline=0x{d:0{W//4}X}  "
              f"(deadline 5 ticks in the past across wrap)")
        print(f"                  plain unsigned (now>=deadline) = {n >= d}  <-- WRONG"
              f"   serial rule fires = True  <-- CORRECT")

    return all(results)


def main():
    print("A1 wrap-safe time -- z3 proof of the serial-number (RFC-1982) fire rule")
    print("rule:    fire = ( (now - deadline)[W-1] == 0 )  ==  signed_W(now-deadline) >= 0")
    print("horizon: every live deadline within H = 2^(W-1) ticks ahead of `now`")
    all_ok = True
    for W in WIDTHS:
        all_ok &= run_width(W)
    print("\n" + ("=" * 70))
    if all_ok:
        print(f"ALL PROPERTIES PROVEN for widths {WIDTHS}.  Serial-number fire rule is")
        print("sound and loses no deadline across wrap, within the half-range horizon.")
        sys.exit(0)
    else:
        print("A PROPERTY FAILED -- see above.")
        sys.exit(1)


if __name__ == "__main__":
    main()
