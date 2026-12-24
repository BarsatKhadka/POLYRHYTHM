#!/usr/bin/env python3
"""mutate_xl.py -- scaled-up mutation generator/applier for the WHOLE-RTL sweep.

Self-contained (run with `python3 -I`, isolated -- nothing is imported from the
untrusted cwd). This is the superset generator for formal/mutation_sweep/xl; it is
*additive* to formal/mutation_sweep/mutate.py and never modifies it.

Over the base mutate.py it:
  * raises the per-family cap so the population spans the whole module, not a
    6-per-family sample (target: several hundred mutants across all modules);
  * adds two mutation families on the hand-written Verilog (where they are
    semantically meaningful rather than flat-netlist noise):
        - const_zero_one : flip 1'b0 <-> 1'b1  (0<->1 constant perturbation)
        - mux_swap       : swap the arms of a single-line ternary  `c?A:B` -> `c?B:A`
    (the inverted-condition family is already covered by the operator flips
     ==/!=, &/|, </<=, which invert exactly the decision a condition makes);
  * keeps the base families: operator flips (+/-, &/|, ==/!=, </<=, >=/>, ~drop),
    constant +1 (dec/hex), dropped combinational assign, off-by-one index/width.

Modes:
  catalog   <file> <tag>        -> id<TAB>family<TAB>lineno<TAB>desc   (Verilog)
  apply     <file> <tag> <id> <out>
  mlcatalog <file>              -> same, for Hardcaml (.ml) sources
  mlapply   <file> <id> <out>

Deliberately NOT included: duplicated-assignment mutations. A duplicated
combinational `assign` is a multiply-driven-net compile error (a trivial,
dishonest kill); a duplicated nonblocking `<=` to the same signal is a pure
no-op (a trivial equivalent). Both would inflate the count without testing the
suite, which the honesty bar forbids.
"""
import re
import sys

# ------------------------------------------------------------------ Verilog ---
def _op_rules():
    return [
        ("op_add_sub", re.compile(r" \+ "), lambda m: " - "),
        ("op_sub_add", re.compile(r" - "),  lambda m: " + "),
        ("op_eq_ne",  re.compile(r" == "), lambda m: " != "),
        ("op_ne_eq",  re.compile(r" != "), lambda m: " == "),
        ("op_and_or", re.compile(r" & "),  lambda m: " | "),
        ("op_or_and", re.compile(r" \| "), lambda m: " & "),
        ("op_lt_le",  re.compile(r" < "),  lambda m: " <= "),
        ("op_ge_gt",  re.compile(r" >= "), lambda m: " > "),
        ("op_not_drop", re.compile(r"~ "), lambda m: "  "),
    ]

_HEX_RE = re.compile(r"(\d+)'h([0-9a-fA-F]+)")
_DEC_RE = re.compile(r"(\d+)'d(\d+)")
_IDX1_RE = re.compile(r"\[(\d+)\]")
_IDX2_RE = re.compile(r"\[(\d+):(\d+)\]")
_ASSIGN_RE = re.compile(r"^\s*assign\s+")
_ZERO1_RE = re.compile(r"1'b([01])")
# single-line, non-nested ternary:  ? <A> : <B>   (A,B contain no ? : ;)
_TERN_RE = re.compile(r"\? ([^?:;]+?) : ([^?:;]+?)([;)])")

# meaningful lines in a flat generated netlist (unused for hand-written Verilog)
_MEANINGFUL = re.compile(r"instr|pin_in|rx_data|q_empty|q_ready|\binstr\b|"
                         r"4'h[0-9a-f]|2'h[0-3]|5'h|6'h|9'h001|32'd1|8'h01|8'h00|"
                         r"best_|valid|head_|_685_|_663_|parallel_case|casez")

def _hex_bump(m):
    w, v = m.group(1), m.group(2)
    nv = (int(v, 16) + 1) & ((1 << (4 * len(v))) - 1)
    return f"{w}'h{nv:0{len(v)}x}"

def _mask_comments(text):
    out, i, n = [], 0, len(text)
    in_block = in_line = False
    while i < n:
        c = text[i]; nxt = text[i + 1] if i + 1 < n else ""
        if in_block:
            if c == "*" and nxt == "/":
                in_block = False; out.append("  "); i += 2; continue
            out.append("\n" if c == "\n" else " "); i += 1; continue
        if in_line:
            if c == "\n":
                in_line = False; out.append("\n"); i += 1; continue
            out.append(" "); i += 1; continue
        if c == "/" and nxt == "*":
            in_block = True; out.append("  "); i += 2; continue
        if c == "/" and nxt == "/":
            in_line = True; out.append("  "); i += 2; continue
        out.append(c); i += 1
    return "".join(out)

# tags whose source is a flat yosys netlist (restrict to meaningful lines)
FLAT_TAGS = ("seq", "pifo", "pifoma")
# per-family cap: high enough to span the whole module, bounded so no single
# family dominates the population.
CAP_PER_FAMILY = 60

def build_catalog(path, tag):
    with open(path) as fh:
        raw = fh.read()
    lines = raw.splitlines(keepends=True)
    masked_lines = _mask_comments(raw).splitlines(keepends=True)
    flat = tag in FLAT_TAGS
    muts = []

    def add(fam, i, old, new, nth=0):
        muts.append((fam, i + 1, old, new, nth))

    for i, ln in enumerate(lines):
        mln = masked_lines[i] if i < len(masked_lines) else ""
        code = mln.strip()
        if not code:
            continue
        has_eq = "=" in mln
        is_assign = bool(_ASSIGN_RE.match(mln))
        is_nb = "<=" in mln
        meaningful = (not flat) or bool(_MEANINGFUL.search(mln))

        if meaningful and has_eq:
            for fam, rx, fn in _op_rules():
                for mobj in rx.finditer(mln):
                    if fam == "op_lt_le" and is_nb:
                        continue
                    old = mobj.group(0); new = fn(mobj)
                    nth = mln.count(old, 0, mobj.start())
                    add(fam, i, old, new, nth)
                    break

        if meaningful and has_eq:
            mh = _HEX_RE.search(mln)
            md = _DEC_RE.search(mln)
            if mh and (not md or mh.start() <= md.start()):
                old = mh.group(0); new = _hex_bump(mh)
                if new != old:
                    add("const_hex", i, old, new, mln.count(old, 0, mh.start()))
            elif md:
                old = md.group(0); new = f"{md.group(1)}'d{int(md.group(2))+1}"
                add("const_dec", i, old, new, mln.count(old, 0, md.start()))

        # 0<->1 constant flip (hand-written Verilog only; meaningful logic bit)
        if (not flat) and has_eq:
            mz = _ZERO1_RE.search(mln)
            if mz:
                old = mz.group(0)
                new = "1'b1" if mz.group(1) == "0" else "1'b0"
                add("const_zero_one", i, old, new, mln.count(old, 0, mz.start()))

        # single-line ternary arm swap (hand-written Verilog only)
        if (not flat) and has_eq:
            mt = _TERN_RE.search(mln)
            if mt:
                a, b = mt.group(1), mt.group(2)
                if a.strip() != b.strip():
                    old = mt.group(0)
                    new = f"? {b} : {a}{mt.group(3)}"
                    add("mux_swap", i, old, new, mln.count(old, 0, mt.start()))

        if is_assign and not is_nb:
            add("drop_assign", i, ln.rstrip("\n"), "  // DROPPED: " + code, 0)

        if meaningful and has_eq:
            m2 = _IDX2_RE.search(mln)
            m1 = _IDX1_RE.search(mln)
            if m2 and (not m1 or m2.start() <= m1.start()):
                hi, lo = int(m2.group(1)), int(m2.group(2))
                # De-inflation (honesty rule: do not pad the count with trivially
                # equivalent mutants). Dropping the MSB of a FULL wide word
                # [hi:0], hi>=12 -- a 32-bit time/key or 16-bit value/mask bus --
                # is unreachable in simulation (fire-times stay < 2^30; the real
                # wrap/sign bit is exercised separately by wrap_tb), so it is a
                # trivially-equivalent mutant by construction. Skip it. Narrow
                # fields (counters, pin indices, byte lanes like [15:8]) are kept:
                # an off-by-one there is a genuine datapath fault.
                trivial_msb = (lo == 0 and hi >= 12)
                if hi >= 1 and hi - 1 >= lo and not trivial_msb:
                    old = m2.group(0); new = f"[{hi-1}:{lo}]"
                    add("idx_width", i, old, new, mln.count(old, 0, m2.start()))
            elif m1:
                nidx = int(m1.group(1))
                if nidx >= 1:
                    old = m1.group(0); new = f"[{nidx-1}]"
                    add("idx_offby1", i, old, new, mln.count(old, 0, m1.start()))

    caps, out = {}, []
    for fam, lineno, old, new, nth in muts:
        caps[fam] = caps.get(fam, 0) + 1
        if caps[fam] > CAP_PER_FAMILY:
            continue
        out.append((fam, lineno, old, new, nth))
    return out

def apply_mut(path, tag, mid, out):
    cat = build_catalog(path, tag)
    fam, lineno, old, new, nth = cat[mid]
    with open(path) as fh:
        lines = fh.readlines()
    i = lineno - 1
    ln = lines[i]
    if new.lstrip().startswith("// DROPPED"):
        lines[i] = new + "\n"
    else:
        idx, start = -1, 0
        for _ in range(nth + 1):
            idx = ln.find(old, start); start = idx + 1
        if idx < 0:
            raise SystemExit(f"apply: pattern not found id={mid} line={lineno} old={old!r}")
        lines[i] = ln[:idx] + new + ln[idx + len(old):]
    with open(out, "w") as fh:
        fh.writelines(lines)

# ------------------------------------------------------------------- OCaml ---
def _mask_ocaml(text):
    out, i, n, depth = [], 0, len(text), 0
    while i < n:
        c = text[i]; nxt = text[i + 1] if i + 1 < n else ""
        if c == "(" and nxt == "*":
            depth += 1; out.append("  "); i += 2; continue
        if c == "*" and nxt == ")" and depth > 0:
            depth -= 1; out.append("  "); i += 2; continue
        if depth > 0:
            out.append("\n" if c == "\n" else " "); i += 1; continue
        out.append(c); i += 1
    return "".join(out)

_ML_OPS = [
    ("op_add_i", " +:. ", " -:. "),
    ("op_sub_i", " -:. ", " +:. "),
    ("op_add",   " +: ",  " -: "),
    ("op_sub",   " -: ",  " +: "),
    ("op_and",   " &: ",  " |: "),
    ("op_or",    " |: ",  " &: "),
    ("op_eq_i",  " ==:. ", " <>:. "),
    ("op_ne_i",  " <>:. ", " ==:. "),
    ("op_eq",    " ==: ",  " <>: "),
    ("op_le_lt", " <=: ",  " <: "),
    ("op_lt_le", " <: ",   " <=: "),
    ("op_ge_gt", " >=: ",  " >: "),
    ("op_gt_ge", " >: ",   " >=: "),
    ("op_not_drop", "~: ",  ""),
]
_ML_CONST = re.compile(r"(\+:\.|-:\.|==:\.|<>:\.|<=:\.|<:|>=:\.|>:) (\d+)")
_ML_WIDTHK = re.compile(r"(of_int ~width:\d+ )(\d+)")

def build_ml_catalog(path):
    with open(path) as fh:
        raw = fh.read()
    lines = raw.splitlines(keepends=True)
    masked = _mask_ocaml(raw).splitlines(keepends=True)
    muts = []

    def add(fam, i, old, new, nth):
        muts.append((fam, i + 1, old, new, nth))

    for i, ln in enumerate(lines):
        mln = masked[i] if i < len(masked) else ""
        if not mln.strip():
            continue
        for fam, tok, rep in _ML_OPS:
            pos = mln.find(tok)
            if pos >= 0:
                nth = mln.count(tok, 0, pos)
                add(fam, i, tok, rep, nth)
        mc = _ML_CONST.search(mln)
        if mc:
            old = mc.group(0); new = f"{mc.group(1)} {int(mc.group(2)) + 1}"
            add("const_val", i, old, new, mln.count(old, 0, mc.start()))
        mw = _ML_WIDTHK.search(mln)
        if mw:
            old = mw.group(0); new = f"{mw.group(1)}{int(mw.group(2)) + 1}"
            add("const_width", i, old, new, mln.count(old, 0, mw.start()))
    return muts

def apply_ml(path, mid, out):
    cat = build_ml_catalog(path)
    fam, lineno, old, new, nth = cat[mid]
    with open(path) as fh:
        lines = fh.readlines()
    i = lineno - 1
    ln = lines[i]
    idx, start = -1, 0
    for _ in range(nth + 1):
        idx = ln.find(old, start); start = idx + 1
    if idx < 0:
        raise SystemExit(f"apply_ml: pattern not found id={mid} line={lineno} old={old!r}")
    lines[i] = ln[:idx] + new + ln[idx + len(old):]
    with open(out, "w") as fh:
        fh.writelines(lines)

def main():
    mode = sys.argv[1]
    if mode == "catalog":
        path, tag = sys.argv[2], sys.argv[3]
        for mid, (fam, lineno, old, new, nth) in enumerate(build_catalog(path, tag)):
            print(f"{mid}\t{fam}\t{lineno}\tL{lineno}: {old.strip()!r} -> {new.strip()!r}")
    elif mode == "apply":
        path, tag, mid, out = sys.argv[2], sys.argv[3], int(sys.argv[4]), sys.argv[5]
        apply_mut(path, tag, mid, out)
    elif mode == "mlcatalog":
        path = sys.argv[2]
        for mid, (fam, lineno, old, new, nth) in enumerate(build_ml_catalog(path)):
            print(f"{mid}\t{fam}\t{lineno}\tL{lineno}: {old.strip()!r} -> {new.strip()!r}")
    elif mode == "mlapply":
        path, mid, out = sys.argv[2], int(sys.argv[3]), sys.argv[4]
        apply_ml(path, mid, out)
    else:
        raise SystemExit("usage: mutate_xl.py catalog|apply|mlcatalog|mlapply ...")

if __name__ == "__main__":
    main()
