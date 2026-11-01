#!/usr/bin/env python3
# ============================================================================
# A2 (atomic multi-pin appointments) -- FORMAL half.
#
# Today PE-Chip fires one pin per appointment:
#
#       src/pe_soc.v :  if (fire) pins[head_pin] <= head_val[0];
#
# A2 widens the appointment to  (fire_time, pin_mask, values, drive_mode)  and
# the pin driver applies, in ONE clocked assignment, a masked write:
#
#       pins <= (pins & ~mask) | (values & mask)
#
# This script proves the masked-update semantics are correct and atomic, that
# disjoint same-time appointments compose order-independently, and that the
# stated "later-issued wins" conflict rule is a deterministic (total, closed
# form) function on overlapping masks.  It also models the uio_oe (0/1/Z) side
# and a negative control.
#
# Everything is reasoned over ARBITRARY symbolic pin states / masks / values
# (z3 BitVec), so a PROVEN result is a universal statement, not a few tests.
#
#   run:  python3 formal/atomic_multipin_z3.py        (z3 via `import z3`)
# ============================================================================
import sys
import z3

N = 16                      # pins register width: uo_out=pins[7:0], uio_out=pins[15:8]
UIO_MASK = 0xFF00           # the bidirectional (uio) half -- the bits uio_oe gates

DRIVE = 0                   # drive_mode 00: actively drive masked pins; set oe on masked uio
HIZ = 2                     # drive_mode 10: release masked pins; clear oe on masked uio


def upd(p, mask, values):
    """The hardware masked write, as ONE expression: pins <= (pins&~mask)|(values&mask)."""
    return (p & ~mask) | (values & mask)


def oe_upd(oe, mask, mode):
    """Masked output-enable update for the uio half (one expression)."""
    m = mask & UIO_MASK
    return z3.If(mode == DRIVE, oe | m, oe & ~m)


# --- proof harness, same shape as formal/wrap_safe_time_z3.py ---------------
_failures = []


def prove(name, assumptions, claim):
    """PROVEN iff the negation of `claim` is unsat under `assumptions`."""
    s = z3.Solver()
    s.add(assumptions)
    s.add(z3.Not(claim))
    r = s.check()
    ok = (r == z3.unsat)
    print(f"   [{'PROVEN      ' if ok else 'COUNTEREXAMPLE'}] {name}")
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
    print(f"   [{'OK (ctrex)  ' if ok else 'FAILED      '}] {name}"
          + ("  (counterexample exists, as expected)" if ok else ""))
    if not ok:
        _failures.append(name + " [negative control did not refute]")
    return ok


def bv(name):
    return z3.BitVec(name, N)


def zero():
    return z3.BitVecVal(0, N)


# ---------------------------------------------------------------------------
def prop_a_atomic_correctness():
    print("\n(a) ATOMIC CORRECTNESS -- one masked write, no partial state")
    p, M, V = bv('p'), bv('M'), bv('V')
    R = upd(p, M, V)

    # every masked pin equals its values bit
    prove("a1  masked pins take the new value:  (R & M) == (V & M)",
          [], (R & M) == (V & M))
    # every unmasked pin is unchanged
    prove("a2  unmasked pins unchanged:         (R & ~M) == (p & ~M)",
          [], (R & ~M) == (p & ~M))

    # ATOMICITY as confluence: split the single write's mask into ANY two
    # disjoint sub-masks M1,M2 (M1|M2==M, M1&M2==0) carrying the SAME values V.
    # Applying them in either sequential order yields exactly the atomic result,
    # so the end state is independent of how/if the write is decomposed -- there
    # is no order-sensitive intermediate.  (In RTL it is one clocked <= anyway.)
    M1, M2 = bv('M1'), bv('M2')
    partition = [M1 & M2 == zero(), (M1 | M2) == M]
    prove("a3  split-then-apply, order #1 == atomic:  upd(upd(p,M1,V),M2,V) == upd(p,M,V)",
          partition, upd(upd(p, M1, V), M2, V) == R)
    prove("a4  split-then-apply, order #2 == atomic:  upd(upd(p,M2,V),M1,V) == upd(p,M,V)",
          partition, upd(upd(p, M2, V), M1, V) == R)


def prop_b_disjoint_composition():
    print("\n(b) DISJOINT COMPOSITION -- same fire_time, non-overlapping masks")
    p = bv('p')
    M1, V1 = bv('M1'), bv('V1')
    M2, V2 = bv('M2'), bv('V2')
    disjoint = [M1 & M2 == zero()]

    left = upd(upd(p, M1, V1), M2, V2)
    right = upd(upd(p, M2, V2), M1, V1)
    union = upd(p, M1 | M2, (V1 & M1) | (V2 & M2))

    prove("b1  order does not matter:   (M1;M2) == (M2;M1)",
          disjoint, left == right)
    prove("b2  composes to the union:   (M1;M2) == upd(p, M1|M2, merged)",
          disjoint, left == union)


def prop_c_conflict_determinism():
    print("\n(c) CONFLICT RESOLUTION -- overlapping masks, 'later-issued wins'")
    p = bv('p')
    M1, V1 = bv('M1'), bv('V1')
    M2, V2 = bv('M2'), bv('V2')     # appointment #2 issued LATER in program order

    # the fold in insertion order, #2 applied last:
    ordered = upd(upd(p, M1, V1), M2, V2)

    # closed form for 'later wins on overlap':
    #   non-overlap-of-1 keeps V1, everything in M2 takes V2.
    merged_vals = (V1 & (M1 & ~M2)) | (V2 & M2)
    closed = upd(p, M1 | M2, merged_vals)

    prove("c1  ordered fold == single closed-form masked write (=> total function)",
          [], ordered == closed)

    overlap = M1 & M2
    prove("c2  overlap bits equal the LATER writer:  (R & (M1&M2)) == (V2 & (M1&M2))",
          [], (ordered & overlap) == (V2 & overlap))

    # determinism restated: for identical inputs the rule yields identical output
    # (two independent evaluations never differ) -- trivially entailed by c1 but
    # checked directly against a fresh copy of the computation.
    ordered_copy = upd(upd(p, M1, V1), M2, V2)
    prove("c3  rule is deterministic: same inputs -> same output",
          [], ordered == ordered_copy)

    # NEGATIVE CONTROL: drop the tie-break (allow either issue order).  On
    # OVERLAPPING masks the two orders must disagree -- this is exactly why a
    # deterministic rule is required.  Expect a counterexample.
    other_order = upd(upd(p, M2, V2), M1, V1)
    expect_counterexample(
        "c4  NEG CONTROL: without a tie-break the two orders disagree on overlap",
        [M1 & M2 != zero()], ordered == other_order)


def prop_oe_drive_mode():
    print("\n(d) DRIVE_MODE / uio_oe -- masked output-enable, 0/1/Z handling")
    oe, M = bv('oe'), bv('M')
    m_uio = M & UIO_MASK

    drv = oe_upd(oe, M, DRIVE)
    hiz = oe_upd(oe, M, HIZ)

    prove("d1  DRIVE sets oe on masked uio pins:   (drv & m_uio) == m_uio",
          [], (drv & m_uio) == m_uio)
    prove("d2  HIZ clears oe on masked uio pins:   (hiz & m_uio) == 0",
          [], (hiz & m_uio) == zero())
    prove("d3  DRIVE leaves non-masked-uio oe bits unchanged",
          [], (drv & ~m_uio) == (oe & ~m_uio))
    prove("d4  HIZ leaves non-masked-uio oe bits unchanged",
          [], (hiz & ~m_uio) == (oe & ~m_uio))
    # oe only ever touches the uio half -- the uo_out half is never gated.
    prove("d5  oe update never touches the uo_out (lower) half",
          [], (drv & ~z3.BitVecVal(UIO_MASK, N)) == (oe & ~z3.BitVecVal(UIO_MASK, N)))

    # NEGATIVE CONTROL: a buggy update that uses the WHOLE mask (not mask&UIO)
    # would gate lower-half pins too -- must be refutable.
    bad = z3.If(M == M, oe | M, oe)   # oe | M  (wrong: ignores UIO_MASK)
    expect_counterexample(
        "d6  NEG CONTROL: using full mask (not mask&UIO) corrupts non-uio oe",
        [], (bad & ~z3.BitVecVal(UIO_MASK, N)) == (oe & ~z3.BitVecVal(UIO_MASK, N)))


def main():
    print("A2 atomic multi-pin appointments -- z3 proof of masked-write semantics")
    print(f"model:   pins[{N-1}:0], masked write  pins <= (pins & ~mask) | (values & mask)")
    print(f"         uio half = 0x{UIO_MASK:04X}  (bits uio_oe gates)")
    print("conflict rule: later-issued appointment wins per overlapping pin")

    prop_a_atomic_correctness()
    prop_b_disjoint_composition()
    prop_c_conflict_determinism()
    prop_oe_drive_mode()

    print("\n" + ("=" * 72))
    if not _failures:
        print("ALL PROPERTIES PROVEN.  The masked write is atomic and correct, disjoint")
        print("same-time appointments compose order-independently, and the later-wins")
        print("conflict rule is a deterministic closed-form function.")
        sys.exit(0)
    else:
        print(f"{len(_failures)} CHECK(S) FAILED:")
        for f in _failures:
            print(f"  - {f}")
        sys.exit(1)


if __name__ == "__main__":
    main()
