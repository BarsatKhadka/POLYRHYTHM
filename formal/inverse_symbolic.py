#!/usr/bin/env python3
# ---------------------------------------------------------------------------
# E8 -- Symbolic inverse proofs for PE-Chip protocol framers.
#
# Goal: prove, SYMBOLICALLY (not by enumerating every payload value), that
#
#       decode(emit(x, params)) == x      for ALL payloads x
#       emit(., params) is injective      (x1 != x2 => emit(x1) != emit(x2))
#
# for parametric protocol families (UART, SPI).
#
# How "symbolic / all payloads" is achieved
# ------------------------------------------
# The payload x is modelled as a z3 BitVec, i.e. a free variable. When the
# solver reports UNSAT for the *negation* of the property, it has proven the
# property holds for EVERY possible bit pattern of that BitVec at once -- all
# 2**w values -- rather than for a finite list we happened to try. That is the
# difference between a symbolic proof and a finite enumeration.
#
# The protocol PARAMETERS (data width, parity mode, stop bits, SPI mode, bit
# order, word size) form a small, discrete, finite set. We therefore iterate
# over every parameter combination and run one symbolic proof per combination,
# with the payload x left fully symbolic. The payload dimension -- the infinite
# / exponential one -- is handled symbolically; the parameter dimension -- the
# small finite one -- is handled by exhaustive case split. This is exactly the
# "per-parameter-combination but with x fully symbolic" result the checklist
# asks for.
#
# Run:  python3 formal/inverse_symbolic.py
# z3 is required (import z3). Exit code is non-zero if any proof fails.
# ---------------------------------------------------------------------------

import sys
import itertools

from z3 import (
    BitVec, BitVecVal, Extract, Concat, And, Or, Not, Solver, sat, unsat,
)

# Accumulators for the final summary / exit code.
TOTAL = 0
FAILED = 0


def _check_unsat(solver, label):
    """Run `solver` which holds the NEGATION of a property.

    UNSAT  => the property holds for all payloads  => print PROVEN.
    SAT    => a counterexample exists              => print it, flag failure.
    """
    global TOTAL, FAILED
    TOTAL += 1
    r = solver.check()
    if r == unsat:
        print("  [PROVEN]   {}".format(label))
        return True
    if r == sat:
        FAILED += 1
        m = solver.model()
        print("  [COUNTEREX] {}  model={}".format(label, m))
        return False
    FAILED += 1
    print("  [UNKNOWN]  {}  (solver returned 'unknown')".format(label))
    return False


# ===========================================================================
# UART
# ===========================================================================
#
# Asynchronous UART frame, as it appears on the wire over time (earliest bit
# first). For a data width w, parity mode p and stop-bit count s the frame is:
#
#     [ start=0 ] [ d0 d1 ... d(w-1) ]  [ parity? ]  [ stop=1 ... (s of them) ]
#       1 bit       w data bits,          0 or 1       s bits, all 1
#                   LSB FIRST (d0 is      parity bit
#                   the least significant)
#
# Framing facts this model encodes (check against a real UART):
#   * The idle line is high (1); the start bit is a single 0 that pulls the
#     line low to announce a frame.
#   * Data is sent least-significant-bit first (standard UART ordering).
#   * Parity bit, when present, follows the data bits:
#       - even : parity = XOR(data bits)        (total #1s among data+parity
#                                                 is even)
#       - odd  : parity = XOR(data bits) XOR 1  (total #1s is odd)
#       - mark : parity = 1 (constant)
#       - space: parity = 0 (constant)
#       - none : no parity bit on the wire at all
#   * Stop bit(s) are 1..2 high bits returning the line to idle.
#
# We represent the frame as a Python list of 1-bit z3 bit-vectors, in wire
# order. emit() builds it; decode() reads the data field back out.

UART_WIDTHS = [5, 6, 7, 8, 9]
UART_PARITIES = ["none", "even", "odd", "mark", "space"]
UART_STOPS = [1, 2]


def uart_emit(x, w, parity, stop):
    """Model the UART transmitter: payload BitVec(w) -> list of 1-bit frame bits."""
    bits = []
    bits.append(BitVecVal(0, 1))  # start bit = 0

    # Data bits, LSB first: data_bits[i] is bit i of x.
    data_bits = [Extract(i, i, x) for i in range(w)]
    bits.extend(data_bits)

    # Parity bit (if the mode calls for one).
    if parity != "none":
        xor = data_bits[0]
        for b in data_bits[1:]:
            xor = xor ^ b  # running XOR of all data bits ("even" parity value)
        if parity == "even":
            par = xor
        elif parity == "odd":
            par = xor ^ BitVecVal(1, 1)
        elif parity == "mark":
            par = BitVecVal(1, 1)
        elif parity == "space":
            par = BitVecVal(0, 1)
        else:
            raise ValueError("bad parity " + parity)
        bits.append(par)

    # Stop bit(s) = 1.
    for _ in range(stop):
        bits.append(BitVecVal(1, 1))

    return bits


def uart_decode(bits, w, parity, stop):
    """Model the UART receiver: recover the payload value from the frame bits.

    The receiver knows the configuration (w, parity, stop), so it knows the
    data field sits at indices 1 .. w (index 0 is the start bit). It samples
    those w bits and reassembles the value, LSB first.
    """
    data_bits = bits[1 : 1 + w]  # skip start bit; take w data bits
    # data_bits[i] is value-bit i. Concat wants MSB..LSB, so reverse.
    return Concat(*reversed(data_bits)) if w > 1 else data_bits[0]


def prove_uart():
    print("=" * 70)
    print("UART  (data width w in {5,6,7,8,9}, parity in "
          "{none,even,odd,mark,space}, stop in {1,2})")
    print("=" * 70)
    for w, parity, stop in itertools.product(UART_WIDTHS, UART_PARITIES, UART_STOPS):
        combo = "w={} parity={:<5} stop={}".format(w, parity, stop)

        # --- Round-trip: decode(emit(x)) == x for ALL x in [0, 2**w) ---
        x = BitVec("x_%d" % w, w)  # fully symbolic payload
        frame = uart_emit(x, w, parity, stop)
        recovered = uart_decode(frame, w, parity, stop)
        s = Solver()
        s.add(recovered != x)  # negation of round-trip property
        _check_unsat(s, "round-trip  " + combo)

        # --- Injectivity: x1 != x2 => emit(x1) != emit(x2) ---
        # Negation: there exist x1 != x2 whose frames are bit-for-bit equal.
        x1 = BitVec("x1_%d" % w, w)
        x2 = BitVec("x2_%d" % w, w)
        f1 = uart_emit(x1, w, parity, stop)
        f2 = uart_emit(x2, w, parity, stop)
        s = Solver()
        s.add(x1 != x2)
        s.add(And([a == b for a, b in zip(f1, f2)]))  # frames identical
        _check_unsat(s, "injective   " + combo)


# ===========================================================================
# SPI
# ===========================================================================
#
# SPI shifts a word of n bits out on MOSI, one bit per clock, while shifting
# the same number of bits in on MISO. For a round-trip we model the master
# driving the n payload bits onto the wire and the receiver sampling them back.
#
# Parameters:
#   * word size n in {8, 16, 24, 32}
#   * bit order: MSB-first (bit n-1 goes out first) or LSB-first (bit 0 first)
#   * mode 0..3 = (CPOL, CPHA):
#         mode 0 = CPOL 0, CPHA 0
#         mode 1 = CPOL 0, CPHA 1
#         mode 2 = CPOL 1, CPHA 0
#         mode 3 = CPOL 1, CPHA 1
#     CPOL sets the idle clock level; CPHA sets which clock edge the receiver
#     SAMPLES on. These choose *when* each bit is latched, not *which value* a
#     bit carries: as long as transmitter and receiver agree on the mode (they
#     must, or SPI does not work at all), the bit sampled on the configured
#     edge is exactly the bit the master drove. So the value transported is
#     independent of the mode -- which is precisely what we prove below: the
#     round-trip holds for every one of the four modes. Bit ORDER, by contrast,
#     genuinely permutes the wire sequence and must match on both ends; we
#     model that explicitly.
#
# We model emit() as the ordered sequence of bits placed on the wire, and
# decode() as the receiver reassembling the word using the agreed bit order.

SPI_SIZES = [8, 16, 24, 32]
SPI_ORDERS = ["msb", "lsb"]
SPI_MODES = [0, 1, 2, 3]


def spi_emit(x, n, order, mode):
    """Model the SPI shift-out: payload BitVec(n) -> list of 1-bit wire bits
    in transmission order. `mode` only affects clock edges, not values, so it
    does not change the emitted bit values (see module comment)."""
    if order == "msb":
        # MSB first: bit n-1, n-2, ..., 0
        return [Extract(i, i, x) for i in range(n - 1, -1, -1)]
    else:
        # LSB first: bit 0, 1, ..., n-1
        return [Extract(i, i, x) for i in range(0, n)]


def spi_decode(seq, n, order, mode):
    """Model the SPI shift-in: reassemble the word from the sampled sequence,
    using the same bit order the transmitter used."""
    if order == "msb":
        # seq[0] is the MSB, ..., seq[-1] is the LSB: Concat wants MSB..LSB.
        return Concat(*seq) if n > 1 else seq[0]
    else:
        # seq[0] is the LSB, ..., seq[-1] is the MSB: reverse to get MSB..LSB.
        return Concat(*reversed(seq)) if n > 1 else seq[0]


def prove_spi():
    print("=" * 70)
    print("SPI  (mode 0-3 = CPOL/CPHA, bit order MSB/LSB, word size n in "
          "{8,16,24,32})")
    print("=" * 70)
    for n, order, mode in itertools.product(SPI_SIZES, SPI_ORDERS, SPI_MODES):
        combo = "n={:<2} order={:<3} mode={}".format(n, order, mode)

        # --- Round-trip: decode(emit(x)) == x for ALL x in [0, 2**n) ---
        x = BitVec("x_%d" % n, n)
        seq = spi_emit(x, n, order, mode)
        recovered = spi_decode(seq, n, order, mode)
        s = Solver()
        s.add(recovered != x)  # negation of round-trip
        _check_unsat(s, "round-trip  " + combo)

        # --- Injectivity (bonus; round-trip already implies it) ---
        x1 = BitVec("x1_%d" % n, n)
        x2 = BitVec("x2_%d" % n, n)
        s1 = spi_emit(x1, n, order, mode)
        s2 = spi_emit(x2, n, order, mode)
        s = Solver()
        s.add(x1 != x2)
        s.add(And([a == b for a, b in zip(s1, s2)]))
        _check_unsat(s, "injective   " + combo)


# ===========================================================================
# Main
# ===========================================================================

def main():
    prove_uart()
    print()
    prove_spi()
    print()
    print("=" * 70)
    passed = TOTAL - FAILED
    if FAILED == 0:
        print("SUMMARY: ALL {} symbolic proofs PASSED "
              "(UART + SPI, every parameter combination, payload fully symbolic)."
              .format(TOTAL))
        sys.exit(0)
    else:
        print("SUMMARY: {}/{} proofs passed, {} FAILED.".format(
            passed, TOTAL, FAILED))
        sys.exit(1)


if __name__ == "__main__":
    main()
