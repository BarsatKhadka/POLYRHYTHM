#!/usr/bin/env python3
"""Sanitize the IHP sg13g2 behavioural cell models for Icarus Verilog + SDF.

The vendor models use state-dependent specify paths:

    specify
        if (B1 == 1'b0) (posedge A1 => (X:A1)) = (0.0,0.0);
        ifnone          (posedge A1 => (X:A1)) = (0.0,0.0);
        ...

Icarus rejects `ifnone` on an edge-sensitive path ("sorry: ifnone with an
edge-sensitive path is not supported"). The specify delays are all (0.0,0.0)
placeholders anyway -- the real numbers come from the SDF -- and OpenSTA writes
plain (unconditional) IOPATHs with no COND, so collapsing the conditional paths
to a single unconditional path per (edge,in=>out) is exactly consistent with the
annotation. We drop every `if (...)` path and demote `ifnone` to unconditional.

Usage: sanitize_models.py <in.v> <out.v>
"""
import sys, re

def main():
    src = open(sys.argv[1]).read().splitlines(keepends=True)
    if_re = re.compile(r'^\s*if\s*\(.*\)\s*$')
    ifnone_re = re.compile(r'^\s*ifnone\s*$')
    out = []
    i = 0
    dropped = demoted = 0
    while i < len(src):
        line = src[i]
        if if_re.match(line):          # drop condition line + its path line
            i += 2; dropped += 1; continue
        if ifnone_re.match(line):      # drop the keyword, keep the path unconditional
            i += 1; demoted += 1; continue
        out.append(line); i += 1
    open(sys.argv[2], 'w').writelines(out)
    sys.stderr.write("sanitize_models: dropped %d conditional paths, "
                     "demoted %d ifnone defaults\n" % (dropped, demoted))

if __name__ == '__main__':
    main()
