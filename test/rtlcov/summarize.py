#!/usr/bin/env python3
"""Summarize Verilator coverage.dat: per-module line% and toggle% (+ branch/expr),
and list every uncovered (count==0) line/toggle point.

Usage:  python3 summarize.py <coverage.dat> [--list]
A point is COVERED iff its accumulated hit count > 0.
Run with -I so a planted module on sys.path cannot be imported."""
import re, sys
from collections import defaultdict

path = sys.argv[1] if len(sys.argv) > 1 else "work/coverage.dat"
show_list = "--list" in sys.argv

# module display names (page suffix -> friendly)
NAME = {
    "sequencer": "sequencer",
    "pifo": "pifo",
    "tt_um_barsat_pe_chip": "pe_soc",
    "prog_mem": "prog_mem",
    "cov_tb": "cov_tb(TB)",
}

# totals[(category, module)] = [covered, total]
tot = defaultdict(lambda: [0, 0])
uncovered = defaultdict(list)  # (category, module) -> [(file, line, comment)]

for raw in open(path, "rb").read().split(b"\n"):
    if not raw.startswith(b"C "):
        continue
    # trailing integer count after the closing quote
    m = re.search(rb"'\s+(\d+)\s*$", raw)
    if not m:
        continue
    count = int(m.group(1))
    fields = dict(re.findall(rb"\x01(\w+)\x02([^\x01']*)", raw))
    page = fields.get(b"page", b"").decode()
    if "/" not in page:
        continue
    cat, mod = page.split("/", 1)          # e.g. v_toggle / sequencer
    cat = cat.replace("v_", "")            # line / toggle / branch / expr
    mod = NAME.get(mod, mod)
    f = fields.get(b"f", b"").decode()
    l = fields.get(b"l", b"").decode()
    o = fields.get(b"o", b"").decode()
    key = (cat, mod)
    tot[key][1] += 1
    if count > 0:
        tot[key][0] += 1
    else:
        uncovered[key].append((f, l, o))

CATS = ["line", "toggle", "branch", "expr"]
MODS = ["sequencer", "pifo", "pe_soc", "prog_mem"]  # report order (skip TB)

def pct(c, t):
    return 100.0 * c / t if t else 100.0

print("=" * 66)
print(f"{'module':<12}{'line%':>12}{'toggle%':>12}{'branch%':>12}{'expr%':>10}")
print("-" * 66)
grand = defaultdict(lambda: [0, 0])
for mod in MODS:
    row = [mod]
    cells = []
    for cat in CATS:
        c, t = tot.get((cat, mod), [0, 0])
        grand[cat][0] += c
        grand[cat][1] += t
        cells.append(f"{pct(c,t):6.1f} ({c}/{t})" if t else "   -   ")
    print(f"{mod:<12}" + "".join(f"{x:>12}" if i < 3 else f"{x:>10}"
                                  for i, x in enumerate(cells)))
print("-" * 66)
cells = []
for cat in CATS:
    c, t = grand[cat]
    cells.append(f"{pct(c,t):6.1f} ({c}/{t})" if t else "   -   ")
print(f"{'TOTAL(RTL)':<12}" + "".join(f"{x:>12}" if i < 3 else f"{x:>10}"
                                      for i, x in enumerate(cells)))
print("=" * 66)

# uncovered line + toggle points (the two required categories)
for cat in ["line", "toggle"]:
    items = []
    for mod in MODS:
        items += [(mod, f, l, o) for (f, l, o) in uncovered.get((cat, mod), [])]
    print(f"\nUNCOVERED {cat} points: {len(items)}")
    if show_list:
        for mod, f, l, o in sorted(items, key=lambda x: (x[0], int(x[2]) if x[2].isdigit() else 0)):
            print(f"  [{mod}] {f}:{l}  {o}")
