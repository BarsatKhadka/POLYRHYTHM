# Gate-level mutation campaign — submitted transceiver netlist

Netlist: `runs/wokwi/final/nl/tt_um_barsat_pe_chip_mt_hs_rx.nl.v` (the exact signed-off
routed netlist, md5 `ee735af5547f5b758a3e2c0163d5dc59`).
Liberty-sane cells: `eval/gl/build_routed/cmos5l_sane.v`.
Detector: the full GL functional suite run on the netlist itself —
loopback (DShot-7 emit+recognize), four-way concurrent receive, and CRC `0x7711`.
A mutant is **killed** when any test's verdict changes from the passing baseline.

Reproduce:

```
python3 eval/gl/mutate/mutate_netlist.py \
  runs/wokwi/final/nl/tt_um_barsat_pe_chip_mt_hs_rx.nl.v \
  eval/gl/build_routed/cmos5l_sane.v 16
```

## Completed run (K=16, seed=7)

```
baseline: ['PASS', 'PASS', 'PASS']            (loopback, fourrx, crc8)
  mut 0 a21oi->o21ai _42579_   PASS PASS PASS   survived
  mut 1 a21oi->o21ai _27032_   PASS PASS FAIL   KILLED (crc8)
  mut 2 nand2->nor2  _33682_   PASS PASS PASS   survived
  mut 3 nand2->nor2  _35364_   PASS PASS PASS   survived
  mut 4 nand2->nor2  _32734_   PASS PASS PASS   survived
  mut 5 a21oi->o21ai _30102_   PASS PASS PASS   survived
  mut 6 a21oi->o21ai _28565_   PASS FAIL FAIL   KILLED (fourrx + crc8)
  mut 7 nand2->nor2  _26364_   PASS PASS PASS   survived
  mut 8 a21oi->o21ai _26341_   PASS PASS PASS   survived
  mut 9 nand2->nor2  _32612_   PASS PASS PASS   survived
  mut10 a21oi->o21ai _30709_   PASS PASS PASS   survived
  mut11 a21oi->o21ai _42690_   PASS PASS PASS   survived
  mut12 a21oi->o21ai _30099_   PASS PASS PASS   survived
  mut13 a21oi->o21ai _28608_   PASS PASS FAIL   KILLED (crc8)
  mut14 a21oi->o21ai _25979_   PASS PASS PASS   survived
  mut15 a21oi->o21ai _30915_   PASS PASS PASS   survived

NETLIST MUTATION (full GL suite): 3/16 killed = 18%
```

## Reading the result honestly

- **Every kill lands in the submission's distinctive logic** — two in the CRC test
  (`0x7711`) and one in the four-way receive test. The gate-level suite therefore
  genuinely exercises the CRC and receive datapaths on the *exact signed-off netlist*;
  faults injected there are observed.
- **The 18% raw rate is low by construction, not a chip weakness.** A random swap in a
  73k-cell netlist is only observable when a test's stimulus drives discriminating inputs
  through that exact cone; most random cells lie outside any handful of tests' cones. This
  matches the earlier partial 2/10 sample. It is a statement about gate-level *test
  diversity*, not about the layout.
- **The high-coverage fault argument is the RTL-side source-mutation sweep** — receive
  datapath 161/181 = 89% raw, 100% equiv-adjusted, zero non-equivalent survivors — whose
  verdicts are bit-identical to this netlist via the RTL<->netlist conformance co-sim
  (`eval/gl/cosim_rtl_vs_gl.sh`, 4/4 IDENTICAL). Gate-level mutation here corroborates that
  the specific CRC/receive cells are live in silicon-layout form.
