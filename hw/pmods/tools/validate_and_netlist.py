#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
validate_and_netlist.py -- check the Pmod .kicad_sch files and emit netlists.

KiCad's own CLI (kicad-cli) is NOT installed in this environment, so validation
here is: (1) the parentheses balance, (2) the top-level token is `kicad_sch`, and
(3) the file round-trips through a minimal S-expression reader.  We additionally
*derive* a flat netlist from each file by matching every (global_label) anchor
coordinate to the absolute coordinate of a component pin, which both documents
connectivity and cross-checks that the generator wired things where it claims.

All placements use rotation 0, so absolute pin coord = instance(at) + pin(at).
"""

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
PMODS = os.path.dirname(HERE)
NAMES = ["usb_ls", "eth_10baset", "i2c_pullup", "level_shift"]


def tokenize(s):
    out, i, n = [], 0, len(s)
    while i < n:
        c = s[i]
        if c in "()":
            out.append(c); i += 1
        elif c == '"':
            j = i + 1
            buf = []
            while j < n:
                if s[j] == "\\":
                    buf.append(s[j:j+2]); j += 2; continue
                if s[j] == '"':
                    break
                buf.append(s[j]); j += 1
            out.append('"' + "".join(buf) + '"'); i = j + 1
        elif c.isspace():
            i += 1
        else:
            j = i
            while j < n and not s[j].isspace() and s[j] not in '()"':
                j += 1
            out.append(s[i:j]); i = j
    return out


def parse(tokens):
    pos = 0

    def rd():
        nonlocal pos
        t = tokens[pos]; pos += 1
        if t == "(":
            lst = []
            while tokens[pos] != ")":
                lst.append(rd())
            pos += 1
            return lst
        return t
    return rd()


def unq(t):
    if isinstance(t, str) and len(t) >= 2 and t[0] == '"' and t[-1] == '"':
        return t[1:-1]
    return t


def find_all(node, head):
    res = []
    if isinstance(node, list):
        if node and node[0] == head:
            res.append(node)
        for ch in node:
            res.extend(find_all(ch, head))
    return res


def get(node, head):
    for ch in node:
        if isinstance(ch, list) and ch and ch[0] == head:
            return ch
    return None


def check_balance(text):
    depth = 0
    in_str = False
    esc = False
    first_tok = None
    seen_open = False
    for c in text:
        if in_str:
            if esc:
                esc = False
            elif c == "\\":
                esc = True
            elif c == '"':
                in_str = False
            continue
        if c == '"':
            in_str = True
        elif c == "(":
            depth += 1
            seen_open = True
        elif c == ")":
            depth -= 1
            if depth < 0:
                return False, "unbalanced: extra ')'", None
    if depth != 0:
        return False, f"unbalanced: {depth} unclosed '('", None
    toks = tokenize(text)
    if not toks or toks[0] != "(" or len(toks) < 2:
        return False, "no opening list", None
    first_tok = toks[1]
    return True, "ok", first_tok


def netlist(tree):
    # absolute pin coords for each symbol instance
    symbols = {name_from(libid): None for libid in []}
    # map lib_id -> {pin_number: (x,y)}
    libpins = {}
    for sym in find_all(get(tree, "lib_symbols") or [], "symbol"):
        libid = unq(sym[1])
        if ":" not in libid:
            continue
        pins = {}
        for sub in find_all(sym, "pin"):
            at = get(sub, "at")
            numnode = get(sub, "number")
            if at and numnode:
                x, y = float(at[1]), float(at[2])
                pins[unq(numnode[1])] = (x, y)
        if pins:
            libpins[libid] = pins
    # instances
    pin_at = {}   # (x,y) -> (ref, pin)
    refs = {}
    for inst in tree:
        if not (isinstance(inst, list) and inst and inst[0] == "symbol"):
            continue
        lib = get(inst, "lib_id")
        at = get(inst, "at")
        if not lib or not at:
            continue
        libid = unq(lib[1])
        ox, oy = float(at[1]), float(at[2])
        ref = None
        for p in find_all(inst, "property"):
            if unq(p[1]) == "Reference":
                ref = unq(p[2])
        val = None
        for p in find_all(inst, "property"):
            if unq(p[1]) == "Value":
                val = unq(p[2])
        refs[ref] = val
        for num, (px, py) in libpins.get(libid, {}).items():
            key = (round(ox + px, 2), round(oy + py, 2))
            pin_at[key] = (ref, num)
    # global labels
    nets = {}
    for gl in find_all(tree, "global_label"):
        net = unq(gl[1])
        at = get(gl, "at")
        key = (round(float(at[1]), 2), round(float(at[2]), 2))
        if key in pin_at:
            ref, num = pin_at[key]
            nets.setdefault(net, []).append(f"{ref}.{num}")
        else:
            nets.setdefault(net, [])  # label with no matched pin (dangling)
    return refs, nets


def name_from(libid):
    return libid


def render_net(name, refs, nets):
    out = []
    out.append(f"# PE-Chip Pmod flat netlist -- {name}")
    out.append("# derived by matching global-label anchors to component pin coords")
    out.append("# (schematic capture only; not a laid-out PCB, not fabricated)")
    out.append("")
    out.append("components:")
    for ref in sorted(refs, key=lambda r: (r[0], r)):
        out.append(f"  {ref:<6} {refs[ref]}")
    out.append("")
    out.append("nets:")
    for net in sorted(nets):
        pins = ", ".join(sorted(nets[net]))
        out.append(f"  {net:<12} : {pins if pins else '(no pin matched)'}")
    out.append("")
    return "\n".join(out)


def main():
    all_ok = True
    for name in NAMES:
        path = os.path.join(PMODS, f"{name}.kicad_sch")
        with open(path) as f:
            text = f.read()
        ok, msg, top = check_balance(text)
        status = "WELL-FORMED" if (ok and top == "kicad_sch") else "FAIL"
        if not (ok and top == "kicad_sch"):
            all_ok = False
        print(f"[{status}] {name}.kicad_sch  (top token: {top}; {msg})")
        tree = parse(tokenize(text))
        refs, nets = netlist(tree)
        dangling = [n for n, p in nets.items() if not p]
        print(f"           {len(refs)} components, {len(nets)} nets" +
              (f", DANGLING LABELS: {dangling}" if dangling else ", 0 dangling"))
        netpath = os.path.join(PMODS, f"{name}.net")
        with open(netpath, "w") as f:
            f.write(render_net(name, refs, nets))
        print(f"           wrote {os.path.basename(netpath)}")
    print()
    print("RESULT:", "ALL WELL-FORMED" if all_ok else "SOME FILES FAILED")
    return 0 if all_ok else 1


if __name__ == "__main__":
    sys.exit(main())
