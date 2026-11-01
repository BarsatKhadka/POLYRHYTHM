#!/usr/bin/env python3
"""G6 edge-placement accuracy: compare uo_out[0] edge times between the zero-delay
functional VCD and the SDF-annotated gate VCD.

error(edge_k) = t_gate(k) - t_func(k)   [picoseconds]

Prints a small histogram of the per-edge error and the max error, and (given the
protocol bit period in ns) the timing margin = bit_period / max_error.

Usage: edge_error.py <func.vcd> <gate.vcd> <bit_period_ns> [signal=uo_out] [bit=0]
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
                # VCD drops leading zeros; index from the right for bit `bit`
                b = v[-(bit+1)] if len(v) >= bit+1 else '0'
                if b in '01' and b != last:
                    edges.append((t, b)); last = b
        elif l[0] in '01' and width == 1 and l[1:] == sym:
            b = l[0]
            if b != last:
                edges.append((t, b)); last = b
    return edges

def main():
    func, gate, bitns = sys.argv[1], sys.argv[2], float(sys.argv[3])
    signame = sys.argv[4] if len(sys.argv) > 4 else 'uo_out'
    bit = int(sys.argv[5]) if len(sys.argv) > 5 else 0
    fe = load_edges(func, signame, bit)
    ge = load_edges(gate, signame, bit)
    n = min(len(fe), len(ge))
    # skip the initial reset/X-settle edge (index 0 is the power-up 0)
    errs = []
    for k in range(n):
        if fe[k][1] != ge[k][1]:
            continue  # level mismatch -> not a paired edge, skip
        errs.append(ge[k][0] - fe[k][0])
    # drop the first entry (reset edge, both ~equal) if present; keep real edges
    errs = [e for e in errs]
    if not errs:
        raise SystemExit("no paired edges")
    mx = max(errs); mn = min(errs)
    import statistics
    mean = statistics.mean(errs)
    print("paired edges: %d   func=%d gate=%d" % (len(errs), len(fe), len(ge)))
    print("edge-placement error (gate - functional), picoseconds:")
    print("  min=%d  mean=%.1f  max=%d" % (mn, mean, mx))
    # histogram
    lo, hi = min(errs), max(errs)
    nb = 8
    span = max(1, hi - lo)
    print("  histogram (ps):")
    counts = [0]*nb
    for e in errs:
        idx = min(nb-1, int((e - lo) * nb / (span + 1)))
        counts[idx] += 1
    for i in range(nb):
        b0 = lo + i*span/nb; b1 = lo + (i+1)*span/nb
        bar = '#' * counts[i]
        print("    [%7.0f,%7.0f) %3d %s" % (b0, b1, counts[i], bar))
    bit_ps = bitns * 1000.0
    worst = max(abs(mx), abs(mn))
    print("protocol bit period: %.0f ns = %.0f ps" % (bitns, bit_ps))
    print("max |error| = %d ps  ->  margin = bit/|error| = %.0fx  (%.4f%% of a bit)"
          % (worst, bit_ps/worst if worst else float('inf'), 100.0*worst/bit_ps))

if __name__ == '__main__':
    main()
