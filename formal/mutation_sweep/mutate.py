#!/usr/bin/env python3
"""mutate.py -- programmatic mutation generator + applier for the E16 RTL
mutation sweep. Runs with `python3 -I` (isolated) so nothing is imported from
the untrusted cwd.

Two modes:

  catalog <file> <tag>
      Scan <file> for mutation sites in the required families (operator flips,
      constant perturbations, dropped assignments, off-by-one index/width) and
      print one mutation per line, tab-separated:
          id <TAB> family <TAB> lineno <TAB> description
      The set of sites is a deterministic pure function of the file text, so the
      sweep is reproducible. For the flat generated netlists (sequencer.v,
      pifo.v) we restrict operator/const mutation to SEMANTICALLY MEANINGFUL
      lines (those mentioning primary decode/datapath tokens, or the key compare
      tree) rather than every redundant yosys-emitted net -- this keeps the
      population broad but mostly non-equivalent.

  apply <file> <id> <out>
      Re-derive the same catalog, pick mutation <id>, write the mutated file to
      <out>. Exactly one textual change is made (one occurrence on one line).

A "mutation" is (lineno, old_substr, new_substr, nth) applied to that line only.
"""
import re
import sys

# ---- family transforms ----------------------------------------------------
# Each entry: (family, compiled regex, function old_match_text -> new_text).
# The regex matches a token WITH surrounding context so we don't corrupt
# identifiers or nonblocking <= assignments.

def _op_rules():
    rules = []
    # arithmetic + <-> -   (spaces on both sides: yosys emits "a + b")
    rules.append(("op_add_sub", re.compile(r" \+ "), lambda m: " - "))
    rules.append(("op_sub_add", re.compile(r" - "),  lambda m: " + "))
    # equality == <-> !=
    rules.append(("op_eq_ne",  re.compile(r" == "), lambda m: " != "))
    rules.append(("op_ne_eq",  re.compile(r" != "), lambda m: " == "))
    # bitwise & <-> |  (single, space-delimited; excludes && / || which have no spaces here)
    rules.append(("op_and_or", re.compile(r" & "),  lambda m: " | "))
    rules.append(("op_or_and", re.compile(r" \| "), lambda m: " & "))
    # relational  <  -> <=   and   >= -> >
    rules.append(("op_lt_le",  re.compile(r" < "),  lambda m: " <= "))
    rules.append(("op_ge_gt",  re.compile(r" >= "), lambda m: " > "))
    # unary negation drop:  "~ x" -> " x"   and  "~x" -> "x" (reduction/bitwise not)
    rules.append(("op_not_drop", re.compile(r"~ "), lambda m: "  "))
    return rules

def _const_rules():
    rules = []
    # increment/width constants:  N'hHHH  and  N'dD  -- bump the VALUE by +1.
    rules.append(("const_h_bump", re.compile(r"(\d+)'h([0-9a-fA-F]+)"),
                  lambda m: f"{m.group(1)}'h{m.group(2)[:-1] + ('%x' % ((int(m.group(2),16)+1)&0xf))}"
                            if len(m.group(2))>=1 else m.group(0)))
    rules.append(("const_d_bump", re.compile(r"(\d+)'d(\d+)"),
                  lambda m: f"{m.group(1)}'d{int(m.group(2))+1}"))
    return rules

_HEX_RE = re.compile(r"(\d+)'h([0-9a-fA-F]+)")
_DEC_RE = re.compile(r"(\d+)'d(\d+)")
_IDX1_RE = re.compile(r"\[(\d+)\]")                 # single bit-select [n]
_IDX2_RE = re.compile(r"\[(\d+):(\d+)\]")           # range [hi:lo]
_ASSIGN_RE = re.compile(r"^\s*assign\s+")
_NB_RE = re.compile(r"<=")                           # nonblocking assign marker

# tokens marking a semantically meaningful line in a flat generated netlist
_MEANINGFUL = re.compile(r"instr|pin_in|rx_data|q_empty|q_ready|\binstr\b|"
                         r"4'h[0-9a-f]|2'h[0-3]|5'h|6'h|9'h001|32'd1|8'h01|8'h00|"
                         r"best_|valid|head_|_685_|_663_|parallel_case|casez")


def _hex_bump(text):
    def f(m):
        w, v = m.group(1), m.group(2)
        nv = (int(v, 16) + 1) & ((1 << (4*len(v))) - 1)
        return f"{w}'h{nv:0{len(v)}x}"
    return f

def _mask_comments(text):
    """Return text with all comment characters replaced by spaces (length and
    line structure preserved), so regex matches never land inside a comment and
    offsets still map onto the original."""
    out = []
    i = 0
    n = len(text)
    in_block = False
    in_line = False
    while i < n:
        c = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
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

def build_catalog(path, tag):
    with open(path) as fh:
        raw = fh.read()
    lines = raw.splitlines(keepends=True)
    masked_lines = _mask_comments(raw).splitlines(keepends=True)
    flat = tag in ("seq", "pifo")   # generated flat netlists
    muts = []   # (family, lineno(1-based), old, new, nth_occurrence)

    def add(fam, i, old, new, nth=0):
        muts.append((fam, i + 1, old, new, nth))

    for i, ln in enumerate(lines):
        mln = masked_lines[i] if i < len(masked_lines) else ""
        code = mln.strip()
        if not code:
            continue
        has_eq = "=" in mln                       # a real assignment/expression line
        is_assign = bool(_ASSIGN_RE.match(mln))
        is_nb = "<=" in mln
        meaningful = (not flat) or bool(_MEANINGFUL.search(mln))

        # ---- operator flips (only on logic lines; match on masked, apply to real) ----
        if meaningful and has_eq:
            for fam, rx, fn in _op_rules():
                for mobj in rx.finditer(mln):
                    if fam == "op_lt_le" and is_nb:
                        continue
                    old = mobj.group(0)
                    new = fn(mobj)
                    nth = mln.count(old, 0, mobj.start())
                    add(fam, i, old, new, nth)
                    break   # one mutant per (family,line) to bound the population

        # ---- constant perturbation: bump first hex / dec literal on the line ----
        if meaningful and has_eq:
            mh = _HEX_RE.search(mln)
            md = _DEC_RE.search(mln)
            if mh and (not md or mh.start() <= md.start()):
                old = mh.group(0)
                new = _hex_bump(mln)(mh)
                if new != old:
                    add("const_hex", i, old, new, mln.count(old, 0, mh.start()))
            elif md:
                old = md.group(0)
                new = f"{md.group(1)}'d{int(md.group(2))+1}"
                add("const_dec", i, old, new, mln.count(old, 0, md.start()))

        # ---- dropped assignment: comment out a combinational assign line ----
        if is_assign and not is_nb:
            add("drop_assign", i, ln.rstrip("\n"), "  // DROPPED: " + code, 0)

        # ---- off-by-one index / width (logic lines only, never port/wire decls) ----
        if meaningful and has_eq:
            m2 = _IDX2_RE.search(mln)
            m1 = _IDX1_RE.search(mln)
            if m2 and (not m1 or m2.start() <= m1.start()):
                hi, lo = int(m2.group(1)), int(m2.group(2))
                if hi >= 1 and hi - 1 >= lo:
                    old = m2.group(0); new = f"[{hi-1}:{lo}]"
                    add("idx_width", i, old, new, mln.count(old, 0, m2.start()))
            elif m1:
                nidx = int(m1.group(1))
                if nidx >= 1:
                    old = m1.group(0); new = f"[{nidx-1}]"
                    add("idx_offby1", i, old, new, mln.count(old, 0, m1.start()))

    # deterministic: already in file order. Cap per (family) to keep broad but bounded.
    caps = {}
    CAP = {"seq": 6, "pifo": 7, "soc": 6}.get(tag, 8)
    out = []
    for fam, lineno, old, new, nth in muts:
        key = (fam,)
        caps[key] = caps.get(key, 0) + 1
        if caps[key] > CAP:
            continue
        out.append((fam, lineno, old, new, nth))
    return out

def is_nb_width_only(m):
    return False

def apply_mut(path, mid, out):
    cat = build_catalog(path, TAGS[path])
    fam, lineno, old, new, nth = cat[mid]
    with open(path) as fh:
        lines = fh.readlines()
    i = lineno - 1
    ln = lines[i]
    if new.lstrip().startswith("// DROPPED"):
        lines[i] = new + "\n"
    else:
        # replace the nth occurrence of old on that line
        idx = -1
        start = 0
        for _ in range(nth + 1):
            idx = ln.find(old, start)
            start = idx + 1
        if idx < 0:
            raise SystemExit(f"apply: pattern not found id={mid} line={lineno} old={old!r}")
        lines[i] = ln[:idx] + new + ln[idx + len(old):]
    with open(out, "w") as fh:
        fh.writelines(lines)

# ===========================================================================
#  Hardcaml (OCaml) source mutation -- for lib/seq/seq.ml and rtl/pifo.ml.
#  Type-preserving families only (operator flips + value-constant bumps) so the
#  mutant still builds and emits valid Verilog; the oracle then judges BEHAVIOUR,
#  not the OCaml type checker. Off-by-one index/width + dropped-assignment
#  families are covered on the hand-written Verilog target (pe_soc.v).
# ===========================================================================

def _mask_ocaml(text):
    """Mask (* ... *) comments (nested) with spaces, preserving length/newlines."""
    out = []
    i, n, depth = 0, len(text), 0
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

# operator flips: (family, token, replacement). Longer tokens are tried first so
# "==:." is not clipped to "==:". All tokens are space-delimited in the source.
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
]
_ML_CONST = re.compile(r"(\+:\.|-:\.|==:\.|<>:\.|<=:\.|<:) (\d+)")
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
        # operator flips: longest tokens first; one per (family,line)
        for fam, tok, rep in _ML_OPS:
            pos = mln.find(tok)
            if pos >= 0:
                # avoid double-counting "==: " inside "==:. ": require the masked
                # slice equals the token exactly at pos
                nth = mln.count(tok, 0, pos)
                add(fam, i, tok, rep, nth)
        # value-constant bump after a compare/arith op
        mc = _ML_CONST.search(mln)
        if mc:
            old = mc.group(0)
            new = f"{mc.group(1)} {int(mc.group(2)) + 1}"
            add("const_val", i, old, new, mln.count(old, 0, mc.start()))
        mw = _ML_WIDTHK.search(mln)
        if mw:
            old = mw.group(0)
            new = f"{mw.group(1)}{int(mw.group(2)) + 1}"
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

TAGS = {}

def main():
    mode = sys.argv[1]
    if mode == "catalog":
        path, tag = sys.argv[2], sys.argv[3]
        cat = build_catalog(path, tag)
        for mid, (fam, lineno, old, new, nth) in enumerate(cat):
            desc = f"L{lineno}: {old.strip()!r} -> {new.strip()!r}"
            print(f"{mid}\t{fam}\t{lineno}\t{desc}")
    elif mode == "apply":
        path, tag, mid, out = sys.argv[2], sys.argv[3], int(sys.argv[4]), sys.argv[5]
        TAGS[path] = tag
        apply_mut(path, mid, out)
    elif mode == "mlcatalog":
        path = sys.argv[2]
        cat = build_ml_catalog(path)
        for mid, (fam, lineno, old, new, nth) in enumerate(cat):
            desc = f"L{lineno}: {old.strip()!r} -> {new.strip()!r}"
            print(f"{mid}\t{fam}\t{lineno}\t{desc}")
    elif mode == "mlapply":
        path, mid, out = sys.argv[2], int(sys.argv[3]), sys.argv[4]
        apply_ml(path, mid, out)
    else:
        raise SystemExit("usage: mutate.py catalog <file> <tag> | apply <file> <tag> <id> <out>")

if __name__ == "__main__":
    main()
