#!/usr/bin/env python3
"""Post-process an OpenSTA write_sdf file for Icarus $sdf_annotate.

OpenSTA writes delay triples as min::max with an EMPTY typical field, e.g.
(0.028::0.031), and header fields like (VOLTAGE 1.200::1.200). Icarus's
$sdf_annotate ignores the min/typ/max selector argument and always wants the
typical (middle) value -> "Chosen value not defined" on every empty field.

It also emits (INTERCONNECT a b (0.0::0.0)) lines. This is a CELL-DELAY SDF from
the timing library -- there is no routed parasitic interconnect -- so those are
all zero and Icarus cannot map them to a net path ("Could not find intermodpath").

We therefore:
  1. collapse every  A::B  triple to its LATE/max value B (worst-case late paths);
  2. drop all INTERCONNECT lines (they are zero: no routing in scope);
  3. drop CELL blocks left with no IOPATH/TIMINGCHECK entry (e.g. the top cell,
     which only held interconnect) -- an empty (ABSOLUTE) is malformed to Icarus.

Usage: postprocess_sdf.py <in.sdf> <out.sdf>
"""
import sys, re

def main():
    s = open(sys.argv[1]).read()
    s = re.sub(r'(-?\d+\.?\d*)::(-?\d+\.?\d*)', r'\2', s)       # keep late value
    s = '\n'.join(l for l in s.splitlines() if 'INTERCONNECT' not in l)
    out = []
    for part in re.split(r'(?=^ \(CELL$)', s, flags=re.M):
        if part.strip().startswith('(CELL'):
            if 'IOPATH' in part or 'TIMINGCHECK' in part:
                out.append(part)
        else:
            out.append(part)
    open(sys.argv[2], 'w').write(''.join(out))

if __name__ == '__main__':
    main()
