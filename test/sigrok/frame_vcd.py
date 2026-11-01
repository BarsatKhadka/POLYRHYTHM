#!/usr/bin/env python3
# frame_vcd.py -- add protocol idle framing around a real capture VCD so edge-driven
# sigrok decoders can see the first/last edge. It ONLY prepends/appends idle-level
# samples (the line's documented idle state); it never changes a captured data edge or
# value. Input is PE-Chip's own gen_captures output.
#
#   frame_vcd.py <in.vcd> <out.vcd> pad=<ns> [idle:NAME=0|1 ...]
#
# pad   : how long (in timescale units) of idle to add before and after the data
# idle  : idle logic level to hold for channel NAME during the leading pad. Channels
#         not listed hold their FIRST captured value through the leading pad. All
#         channels hold their LAST captured value through the trailing pad.
import sys, re

def main():
    inp, outp = sys.argv[1], sys.argv[2]
    pad = None
    idle = {}
    for a in sys.argv[3:]:
        if a.startswith("pad="):
            pad = int(a[4:])
        elif a.startswith("idle:"):
            k, v = a[5:].split("=")
            idle[k] = v
    assert pad is not None, "pad=<ns> required"

    header, body = [], []
    name_of = {}            # symbol -> channel name
    in_defs = True
    with open(inp) as f:
        for line in f:
            s = line.rstrip("\n")
            if in_defs:
                header.append(s)
                m = re.match(r"\$var\s+wire\s+1\s+(\S+)\s+(\S+)\s+\$end", s)
                if m:
                    name_of[m.group(1)] = m.group(2)
                if s.strip() == "$enddefinitions $end":
                    in_defs = False
            else:
                body.append(s)

    # parse body into (time, {sym: val}) change list
    changes = []  # list of (t, sym, val)
    t = 0
    for s in body:
        s = s.strip()
        if not s:
            continue
        if s.startswith("#"):
            t = int(s[1:])
        else:
            val, sym = s[0], s[1:]
            changes.append((t, sym, val))

    syms = list(name_of.keys())
    # first value captured per symbol (at earliest time it appears)
    first_val = {}
    last_val = {}
    for (tt, sym, val) in changes:
        if sym not in first_val:
            first_val[sym] = val
        last_val[sym] = val

    t0 = changes[0][0] if changes else 0
    tlast = changes[-1][0] if changes else 0

    out = list(header)
    # leading idle at time 0
    out.append("#0")
    for sym in syms:
        nm = name_of[sym]
        lvl = idle.get(nm, first_val.get(sym, "0"))
        out.append(f"{lvl}{sym}")
    # real capture shifted by +pad (so first real sample starts after the idle)
    shift = pad - t0
    # group changes by time preserving order
    cur_t = None
    for (tt, sym, val) in changes:
        nt = tt + shift
        if nt != cur_t:
            out.append(f"#{nt}")
            cur_t = nt
        out.append(f"{val}{sym}")
    # trailing idle: hold last values for `pad` more units
    out.append(f"#{tlast + shift + pad}")
    for sym in syms:
        out.append(f"{last_val.get(sym,'0')}{sym}")

    with open(outp, "w") as f:
        f.write("\n".join(out) + "\n")
    print(f"framed {inp} -> {outp} (pad={pad}, idle={idle})")

if __name__ == "__main__":
    main()
