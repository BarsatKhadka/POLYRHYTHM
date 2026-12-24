# RTL-level safety proofs (yosys-smtbmc) + teeth

Carries the key TEMPO safety properties **onto the actual generated `src/*.v`**
with `yosys` + `yosys-smtbmc` (BMC + temporal k-induction), with "teeth"
(mutated RTL that MUST produce a counterexample). This is the RTL-proof layer
that closes the gap to the marcosash entry's "proofs on the RTL" bar; it sits
next to `formal/pifo_equiv_synth.ys` (RTL == post-synth netlist) and
`formal/TRUST.md` (trust base + proof-checking status).

## Run

```
source local-flow/env.sh                     # yosys 0.62 (= the version that
                                              # generated src/pifo.v) + yosys-smtbmc + z3 5.3.3
bash   formal/rtl_smtbmc/run_rtl_proofs.sh
```

## How "on the real RTL" is kept honest

This yosys (0.62) does not attach SystemVerilog `bind`-ed checkers (they are
dropped as unused), so to assert over *internal* RTL signals we generate an
annotated copy of the exact src module and splice an `ifdef FORMAL` assertion
block in before `endmodule` (`mk_fv.py`). **Every non-assertion line of the copy
is byte-identical to `src/`**, verified each run by `mk_fv.py --check` (diff of
the copy with the block stripped back out must equal the original). The logic
proven is the shipped RTL, not a re-implementation. Teeth are made by one
textual mutation of the src logic (`mk_teeth.py`), which must then fail.

The SMT flow is `read_verilog -sv -DFORMAL ...; prep -flatten; async2sync;
chformal -lower; write_smt2 -wires` (the `chformal -lower` lowers this yosys's
unified `$check` cells to the `$assert`/`$assume` cells the smt2 backend reads;
`async2sync` lets `$past`-based checks lower).

## Per-property results (all reproduced by the script)

| # | Property | RTL target | Result | Command (smtbmc) |
|---|----------|-----------|--------|------------------|
| 1a | `head_valid`/`head_key` == **min** over valid per-thread heads (compare tree correct) | `src/pifo_headsort.v` | **UNBOUNDED** (k-induction, d=1) | `yosys-smtbmc -i -s z3 -t 1 headsort_min.smt2` |
| 1a | **sorted-packed** per-thread FIFO (`cell[0]`==min of its FIFO), + structural FIFO invariants (`wrptr==(rdptr+count)%Q`, `count<=Q`) | `src/pifo_headsort.v` | **UNBOUNDED** (k-induction, d=1) under the monotone-enqueue **assume** (seq.ml `now` only advances) | `yosys-smtbmc -i -s z3 -t 1 headsort_sorted.smt2` |
| 1c | **zero-jitter** multi-apply: every DUE head fires THIS cycle (`fire_mask_t[k]==due[k]`), no cross-thread delay | `src/pifo_headsort.v` | **UNBOUNDED** (k-induction, d=1) | (same smt2 as 1a-min) |
| 1b | **insert confinement**: a thread inserts only into its owned pins (`ins_mask & ~own(cur) == 0`) | `src/pe_soc_mt.v` + `pifo.v` + `sequencer.v` (full SoC) | **UNBOUNDED** (k-induction) | `yosys-smtbmc -i -s z3 -t 5 mt_iso.smt2` |
| 1b | **pin-update confinement**: shared `pins` register only changes inside the fired head's mask | full SoC | **UNBOUNDED** (k-induction) | (same smt2; BMC: `-t 20 mt_iso.smt2`) |
| 1b | **head-mask confined** to exactly one owner (invariant over internal PIFO cells) | full SoC | **BOUNDED**, BMC depth 16 from reset (not k-inducible from SoC ports; grows ~exp beyond ~16) | `yosys-smtbmc -s z3 -t 16 mt_hc.smt2` |

Notes on honesty:
- `src/pifo.v` (the shipped sorted *shift-register* PIFO) is a **flattened
  generated netlist** with no named cell array, so its head==cell[0]==min is not
  directly k-inducible on it. We prove head==min UNBOUNDED on the clean
  `src/pifo_headsort.v`, prove the shift-register model unbounded in
  `formal/pifo_sorted_z3.py`, and tie RTL->netlist with `equiv_induct`.
- The full two-trace **self-composition** for non-interference (same thread-A
  program, arbitrary thread-B) is UNBOUNDED only at the z3-model level
  (`formal/noninterference_z3.py`); on the RTL we prove the per-cycle confinement
  invariants (unbounded) and the head confinement (bounded). A SoC-level RTL
  miter is not reachable at feasible BMC depth given the 32-cycle SPI word loader.

## Teeth (mutated RTL that MUST fail -- all confirmed SAT/cex)

| Teeth | Mutation | Failing assert(s) |
|-------|----------|-------------------|
| min | `head_key = min2key(...)` -> `head_key = hkey[0]` | `a_min_ach`, `a_min2/3` |
| zero-jitter | fire loop `if (due[k])` -> `if (due[k] && k==head_tid)` (single-port) | `a_zj1`, `a_zj2` |
| sorted | drop the monotone-enqueue `assume` | sorted-packed assert |
| insert-confine | `ins_mask = raw_mask & own(cur)` -> `ins_mask = raw_mask` | `a_insert_confined` |
| pin-confine | `pins <= (pins&~head_mask)|(head_values&head_mask)` -> `pins <= head_values` | `a_pin_confined` |

## Where we stand vs the marcosash RTL-proof + proof-checked bar

- **Proofs on the RTL (SymbiYosys-equivalent):** MATCHED. `sby`/SymbiYosys is not
  installed here, so we drive `yosys-smtbmc` directly (BMC + k-induction), as the
  repo already does for `equiv_induct`. Four of the six properties close
  **UNBOUNDED** on the real RTL; one closes **BOUNDED** (BMC-16).
- **netlist == RTL for-all-time:** MATCHED. `formal/pifo_equiv_synth.ys`
  (`equiv_induct`, 3537/3537 cells proven, 0 unproven).
- **Teeth / must-fail lemmas:** MATCHED. Five mutated-RTL teeth, each a confirmed
  counterexample.
- **Proof-CHECKED (cake_lpr / LRAT):** NOT YET. No LRAT checker or proof-logging
  SAT solver is installed, and z3-over-bitvectors emits no clausal proof. We do
  not fake a certificate; `formal/TRUST.md` documents the trust base and names
  the exact remaining step (bit-blast -> cadical/kissat LRAT -> cake_lpr).
