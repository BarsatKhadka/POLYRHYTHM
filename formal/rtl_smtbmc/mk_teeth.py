#!/usr/bin/env python3
"""mk_teeth.py SRC.v OUT.v OLD NEW -- make a MUTATED ("teeth") copy of an RTL file.

Applies exactly one textual substitution (OLD -> NEW); errors out if OLD is not
found uniquely. The mutant is a weakened RTL variant for which smtbmc MUST find a
counterexample (SAT/cex) -- the "must-fail lemma" discipline from marcosash.
"""
import sys

src, out, old, new = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
with open(src) as f:
    txt = f.read()
n = txt.count(old)
if n != 1:
    sys.exit(f"mk_teeth: OLD occurs {n} times (need exactly 1):\n  {old!r}")
with open(out, "w") as f:
    f.write(txt.replace(old, new))
print(f"mk_teeth: {out}  <-  mutated 1 site")
