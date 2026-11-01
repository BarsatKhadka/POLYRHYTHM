#!/usr/bin/env python3
"""pin_skew.py -- E22/B5 helpers over a VCD.

Two modes:
  skew  <vcd> <bitA> <bitB> [signal=uo_pd]
        report the time (ps) between the first rising edge of bitA and bitB -- the
        pairwise misalignment of a coordinated multi-pin edge (B5).

  spacing <func.vcd> <gate.vcd> <bit> <tol_ns> [signal=uo_pd]
        pair edges of one bit between a reference (func) and a pad-delayed (gate) run,
        and report the max INTER-EDGE-SPACING error (ps). A uniform pad delay shifts
        every edge equally -> spacing error ~0 (latency, not distortion); the decode
        PASSES iff max spacing error <= tol_ns. Used for the E22 output-pad sweep.
"""
import sys, re

def load_edges(path, signame, bit):
    lines = open(path).read().splitlines()
    sym = None; width = 1
    for l in lines:
        m = re.match(r'\$var \S+ (\d+) (\S+) %s ' % re.escape(signame), l)
        if m:
            sym = m.group(2); width = int(m.group(1)); break
    if sym is None:
        raise SystemExit("signal %s not found in %s" % (signame, path))
    t = 0; last = None; edges = []
    for l in lines:
        if not l: continue
        if l[0] == '#':
            t = int(l[1:])
        elif l[0] == 'b':
            p = l.split()
            if len(p) == 2 and p[1] == sym:
                v = p[0][1:]
                b = v[-(bit + 1)] if len(v) >= bit + 1 else '0'
                if b in '01' and b != last:
                    edges.append((t, b)); last = b
        elif l[0] in '01' and width == 1 and l[1:] == sym:
            b = l[0]
            if b != last:
                edges.append((t, b)); last = b
    return edges

def first_rise(edges):
    for (t, b) in edges:
        if b == '1':
            return t
    return None

def mode_skew(argv):
    vcd = argv[0]; bitA = int(argv[1]); bitB = int(argv[2])
    sig = argv[3] if len(argv) > 3 else 'uo_pd'
    ra = first_rise(load_edges(vcd, sig, bitA))
    rb = first_rise(load_edges(vcd, sig, bitB))
    if ra is None or rb is None:
        print("SKEW bitA=%d bitB=%d : MISSING edge (ra=%s rb=%s)" % (bitA, bitB, ra, rb))
        return
    skew = abs(ra - rb)
    print("SKEW bit%d@%dps vs bit%d@%dps = %d ps (%.1f ns, %.2f clk)"
          % (bitA, ra, bitB, rb, skew, skew / 1000.0, skew / 20000.0))

def mode_spacing(argv):
    func, gate = argv[0], argv[1]; bit = int(argv[2]); tol_ns = float(argv[3])
    sig = argv[4] if len(argv) > 4 else 'uo_pd'
    fe = load_edges(func, sig, bit); ge = load_edges(gate, sig, bit)
    n = min(len(fe), len(ge))
    # inter-edge spacings
    errs = []
    for k in range(1, n):
        sf = fe[k][0] - fe[k - 1][0]
        sg = ge[k][0] - ge[k - 1][0]
        errs.append(sg - sf)
    if not errs:
        print("SPACING bit%d : no paired spacings (fe=%d ge=%d)" % (bit, len(fe), len(ge)))
        return
    mx = max(abs(e) for e in errs)
    ok = mx <= tol_ns * 1000.0
    print("SPACING bit%d : max inter-edge-spacing error = %d ps (%.1f ns)  tol=%.0f ns  %s"
          % (bit, mx, mx / 1000.0, tol_ns, "PASS" if ok else "FAIL"))

if __name__ == '__main__':
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    cmd = sys.argv[1]
    if cmd == 'skew':
        mode_skew(sys.argv[2:])
    elif cmd == 'spacing':
        mode_spacing(sys.argv[2:])
    else:
        raise SystemExit("unknown mode %s" % cmd)
