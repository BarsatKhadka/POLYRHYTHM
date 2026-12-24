#!/usr/bin/env python3
"""mk_fv.py -- build a FORMAL-ANNOTATED copy of a real src/*.v module.

We cannot edit the frozen src/ files, and this Yosys (0.62) does not attach
SystemVerilog `bind`-ed checkers (they are dropped as unused). So to put
assertions on the REAL RTL we generate a copy of the exact src module text and
splice an assertion block in immediately before its `endmodule`.

HONESTY: every non-assertion line of the output is byte-identical to src/. The
caller verifies this with `--check` (diff of the output with the assertion block
stripped back out must equal the original src file). Thus the logic proven is
the shipped RTL, not a re-implementation.

Usage:
  mk_fv.py SRC.v MODULE ASSERT_SNIPPET.vh OUT.v   # generate
  mk_fv.py --check SRC.v OUT.v                     # verify OUT==SRC minus block
"""
import sys

BEGIN = "// >>> FORMAL-ANNOTATION (mk_fv.py) -- added, not in src/ <<<"
END   = "// <<< end FORMAL-ANNOTATION >>>"


def find_endmodule(lines, module):
    in_mod = False
    for i, ln in enumerate(lines):
        s = ln.strip()
        if s.startswith("module ") and module in s:
            in_mod = True
        if in_mod and s.startswith("endmodule"):
            return i
    raise SystemExit(f"mk_fv: no endmodule found for module {module}")


def generate(src, module, snippet, out):
    with open(src) as f:
        lines = f.readlines()
    with open(snippet) as f:
        block = f.read()
    idx = find_endmodule(lines, module)
    ann = [BEGIN + "\n", "`ifdef FORMAL\n", block.rstrip("\n") + "\n",
           "`endif\n", END + "\n"]
    outlines = lines[:idx] + ann + lines[idx:]
    with open(out, "w") as f:
        f.writelines(outlines)
    print(f"mk_fv: wrote {out} ({len(ann)} annotation lines before endmodule)")


def check(src, out):
    with open(src) as f:
        src_lines = f.readlines()
    with open(out) as f:
        out_lines = f.readlines()
    # strip the annotation block back out of out
    stripped, skipping = [], False
    for ln in out_lines:
        if ln.strip() == BEGIN:
            skipping = True
            continue
        if ln.strip() == END:
            skipping = False
            continue
        if not skipping:
            stripped.append(ln)
    if stripped == src_lines:
        print(f"mk_fv --check: OK  {out} minus annotation == {src} (byte-identical)")
        return 0
    print(f"mk_fv --check: MISMATCH {out} vs {src}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    if sys.argv[1] == "--check":
        sys.exit(check(sys.argv[2], sys.argv[3]))
    generate(sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4])
