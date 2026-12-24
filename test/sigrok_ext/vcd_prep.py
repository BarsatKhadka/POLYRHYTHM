#!/usr/bin/env python3
# vcd_prep.py -- prepare an iverilog-dumped VCD (from rtl/sigrok_ext_emit_tb.v) for a
# third-party sigrok decoder.
#
# What it does, and does NOT do:
#   * ps -> ns timescale conversion (iverilog dumps 1ps; sigrok wants a sane rate).
#   * selects/renames 1-bit channels by name (LINE0->TX etc).
#   * trims the long firmware-LOAD phase (a constant idle region) so only the chip's
#     EMISSION window remains. It NEVER alters a captured data edge time or value.
#   * optional framing it ADDS (declared honestly, never silent):
#       --idle NAME=LEVEL : force the leading idle level for channel NAME (a real line
#                           has a defined idle via pull-up/driver; the de-selected chip
#                           output buffer may float/hold 0). Same idea as the existing
#                           test/sigrok/frame_vcd.py.
#       --uart NAME=P_ns  : reconstruct the UART start-bit framing: the chip's data
#                           edges are kept exactly; we assert idle-HIGH up to one bit
#                           period before the first captured data edge (= the start bit
#                           boundary) so a standard idle-high UART decoder can lock.
#       --clock NAME=P_ns:PHASE_ns  : add a RECONSTRUCTED sample clock channel named
#                           NAME on the P_ns grid (rising edge at each bit centre),
#                           for clocked decoders (spi/jtag) whose clock the chip does
#                           not emit on a pin. The DATA is the chip's; the clock is a
#                           reconstruction on the known bit grid -- reported as such.
#       --lead ns / --trail ns : idle padding before/after the window.
import sys, re

def main():
    a = sys.argv
    inp, outp = a[1], a[2]
    sel = {}        # LINE0 -> TX
    idle = {}       # TX -> '1'
    uart = {}       # TX -> period_ns
    clocks = []     # (name, P_ns, phase_ns)
    mark = None     # MARK channel name used as run-start reference
    tile = None     # (name, period_ns, count) replicate a single captured pulse
    markclk = None  # (clkname, P_ns, L_ns, N)  reconstructed clock aligned to MARK
    lead = 2000
    trail = 2000
    i = 3
    while i < len(a):
        t = a[i]
        if t == "--chan":
            k, v = a[i+1].split("="); sel[k] = v; i += 2
        elif t == "--idle":
            k, v = a[i+1].split("="); idle[k] = v; i += 2
        elif t == "--uart":
            # NAME=P_ns  or  NAME=P_ns:L_ns  (L = emit latency, used with --mark)
            k, v = a[i+1].split("=")
            if ":" in v:
                p, L = v.split(":"); uart[k] = (int(p), int(L))
            else:
                uart[k] = (int(v), None)
            i += 2
        elif t == "--clock":
            k, rest = a[i+1].split("="); p, ph = rest.split(":")
            clocks.append((k, int(p), int(ph))); i += 2
        elif t == "--tile":
            k, rest = a[i+1].split("="); per, cnt = rest.split(":")
            tile = (k, int(per), int(cnt)); i += 2
        elif t == "--mark":
            mark = a[i+1]; i += 2
        elif t == "--markclock":
            k, rest = a[i+1].split("="); p, L, N = rest.split(":")
            markclk = (k, int(p), int(L), int(N)); i += 2
        elif t == "--lead":
            lead = int(a[i+1]); i += 2
        elif t == "--trail":
            trail = int(a[i+1]); i += 2
        else:
            raise SystemExit(f"bad arg {t}")

    # ---- parse iverilog VCD (1ps) ----
    name2sym = {}   # channel name -> VCD symbol (iverilog may alias 2 names to 1 sym)
    tscale_ps = 1
    body = []
    with open(inp) as f:
        in_defs = True
        for line in f:
            s = line.rstrip("\n")
            if in_defs:
                m = re.search(r"\$var\s+(?:wire|reg)\s+1\s+(\S+)\s+(\S+)\s+\$end", s)
                if m:
                    name2sym[m.group(2)] = m.group(1)
                if "$timescale" in s:
                    # next non-empty token line gives value; handle inline + multiline
                    pass
                if s.strip() == "$enddefinitions $end":
                    in_defs = False
            else:
                body.append(s)
    # detect timescale (iverilog writes "1ps" on its own line inside $timescale ... $end)
    with open(inp) as f:
        txt = f.read()
    m = re.search(r"\$timescale\s+([0-9]+)\s*(ps|ns|us)\s+\$end", txt, re.S)
    if m:
        unit = m.group(2); val = int(m.group(1))
        tscale_ps = val * {"ps":1, "ns":1000, "us":1000000}[unit]

    # keep only selected input channel names; one sym may fan out to several dst names
    want_syms = {}   # sym -> [dstname, ...]
    for src, dst in sel.items():
        if src not in name2sym:
            raise SystemExit(f"channel {src} not in VCD ({list(name2sym)})")
        want_syms.setdefault(name2sym[src], []).append(dst)

    mark_sym = name2sym.get(mark) if mark else None
    mark_rise_ps = None

    # parse changes -> list of (t_ps, dstname, val)
    changes = []
    t = 0
    for s in body:
        s = s.strip()
        if not s or s.startswith("$"):
            continue
        if s[0] == "#":
            t = int(s[1:]); continue
        val, sym = s[0], s[1:]
        if sym == mark_sym and val == "1" and mark_rise_ps is None:
            mark_rise_ps = t
        if sym in want_syms and val in "01":
            for dst in want_syms[sym]:
                changes.append((t, dst, val))

    if not changes:
        raise SystemExit("no changes for selected channels")

    # ---- trim the load phase: find the real emission window ----
    # With --mark, the window base is the run-start reference edge (precise). Else we
    # locate the LARGEST quiet gap (the load phase is a long constant region); the
    # emission is everything AFTER it.
    times = sorted(set(t for t, _, _ in changes))
    if mark_rise_ps is not None:
        split_t = mark_rise_ps
    else:
        best_gap = 0; split_t = times[0]
        for j in range(1, len(times)):
            g = times[j] - times[j-1]
            if g > best_gap:
                best_gap = g; split_t = times[j]
    # value of each channel just before split_t (carried into the window as its start)
    pre = {}
    for (tt, nm, val) in changes:
        if tt < split_t:
            pre[nm] = val
    win = [(tt, nm, val) for (tt, nm, val) in changes if tt >= split_t]
    if not win:
        win = changes; split_t = times[0]

    # normalize window to ns, zeroed at window start, shifted by lead
    def to_ns(x_ps):
        return (x_ps * tscale_ps) // 1000
    base_ps = split_t if mark_rise_ps is not None else win[0][0]
    out_changes = []  # (t_ns, name, val)
    for (tt, nm, val) in win:
        out_changes.append((to_ns(tt - base_ps) + lead, nm, val))

    # ---- tile a single captured pulse into a periodic train (for the pwm decoder,
    # which needs >=2 periods). The pulse EDGES are the chip's; only the documented
    # frame period repetition is synthetic -- stated in the report. ----
    if tile is not None:
        tname, tper, tcnt = tile
        base_edges = [(t, nm, v) for (t, nm, v) in out_changes if nm == tname]
        tiled = []
        for kk in range(tcnt):
            for (t, nm, v) in base_edges:
                tiled.append((t + kk * tper, nm, v))
        out_changes = [(t, nm, v) for (t, nm, v) in out_changes if nm != tname] + tiled

    dstnames = list(sel.values())
    # initial values at t=0 (idle)
    init = {}
    for nm in dstnames:
        if nm in idle:
            init[nm] = idle[nm]
        elif nm in pre:
            init[nm] = pre[nm]
        else:
            init[nm] = "0"

    # ---- UART reframing: insert a start-bit boundary ----
    # keep chip edges; assert idle-high until one period before the first data edge,
    # then drive low (start bit) at that boundary.
    for nm, (P, L) in uart.items():
        init[nm] = "1"  # idle high
        if L is not None and mark_rise_ps is not None:
            # precise: the start bit begins at the run-start MARK edge (=lead) + L.
            start_t = lead + L
        else:
            # heuristic (no MARK): assume data bit0 == 1, start = first edge - P.
            first_edge = min(t for (t, x, v) in out_changes if x == nm)
            start_t = first_edge - P
            if start_t < 0:
                shift = -start_t
                out_changes = [(t + shift, x, v) for (t, x, v) in out_changes]
                start_t = 0
        out_changes.append((start_t, nm, "0"))

    # ---- reconstructed clock channels ----
    extra_names = []
    last_t = max(t for (t, _, _) in out_changes)
    for (cname, P, phase) in clocks:
        extra_names.append(cname)
        init[cname] = "0"
        tt = phase
        while tt <= last_t:
            out_changes.append((tt, cname, "1"))
            out_changes.append((tt + P // 4, cname, "0"))
            tt += P

    # ---- MARK-aligned reconstructed clock: N rising edges at the bit CENTRES ----
    # center_k = lead + L + P/2 + k*P, referenced to the run-start MARK edge (=lead).
    # The DATA line is the chip's; the clock is reconstructed on the known bit grid.
    if markclk is not None:
        cname, P, L, N = markclk
        extra_names.append(cname)
        init[cname] = "0"
        for k in range(N):
            c = lead + L + P // 2 + k * P
            out_changes.append((c, cname, "1"))
            out_changes.append((c + P // 4, cname, "0"))

    # ---- emit clean 1ns VCD ----
    allnames = dstnames + extra_names
    sym = {nm: chr(ord('!') + k) for k, nm in enumerate(allnames)}
    out = []
    out.append("$timescale 1ns $end")
    for nm in allnames:
        out.append(f"$var wire 1 {sym[nm]} {nm} $end")
    out.append("$enddefinitions $end")
    out.append("#0")
    for nm in allnames:
        out.append(f"{init.get(nm,'0')}{sym[nm]}")
    # sort changes by time, stable
    out_changes.sort(key=lambda x: x[0])
    cur = None
    for (tt, nm, val) in out_changes:
        if tt != cur:
            out.append(f"#{tt}"); cur = tt
        out.append(f"{val}{sym[nm]}")
    end_t = (cur if cur is not None else 0) + trail
    out.append(f"#{end_t}")
    with open(outp, "w") as f:
        f.write("\n".join(out) + "\n")
    print(f"vcd_prep: {inp} -> {outp} | chans={allnames} | window@+{to_ns(base_ps-0)}ns trimmed load, lead={lead}ns trail={trail}ns")

if __name__ == "__main__":
    main()
