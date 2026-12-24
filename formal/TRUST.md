# TEMPO / PE-Chip -- formal verification TRUST BASE and "what is not proved"

This document states, honestly and precisely, what our formal results depend on
and where the remaining gaps are -- in the spirit of the marcosash entry's
"What is not proved" note. It covers the three layers we run:

1. **Model proofs** -- z3/Python (`formal/*_z3.py`): unbounded proofs over an
   abstract transition model written to mirror the RTL/Hardcaml.
2. **RTL proofs** -- `formal/rtl_smtbmc/` : the key properties carried onto the
   *actual generated src/\*.v* with `yosys` + `yosys-smtbmc` (BMC + temporal
   k-induction). See `formal/rtl_smtbmc/README.md` for the per-property results.
3. **RTL == netlist** -- `formal/pifo_equiv_synth.ys` : `equiv_induct` proves the
   shipped PIFO RTL equivalent to its post-synthesis gate netlist
   (3537/3537 $equiv cells proven, 0 unproven).
4. **Externally proof-checked CNF** -- `formal/proofcheck/` : one key combinational
   safety property is bit-blasted to DIMACS, re-solved by a DRAT-logging SAT solver
   (cadical 3.0.1), and its UNSAT is INDEPENDENTLY re-checked by `drat-trim` (Heule's
   DRAT checker). This is the proof-checking layer; see "head-sort argmin" below.

## What we TRUST (the trust base)

Our RTL proofs are valid *modulo* the correctness of:

- **yosys 0.62** -- the Verilog frontend (`read_verilog -sv`), `proc`,
  `async2sync`, `chformal -lower`, `flatten`, and the `write_smt2` backend that
  produces the SMT-LIBv2 transition system. A bug here could mis-model the RTL.
  (Note: `src/pifo.v` was itself *generated* by yosys 0.62 from the Hardcaml
  output, so the same frontend reads it back -- consistent, but shared trust.)
- **z3 5.3.3** -- the SMT solver that discharges every BMC/induction query. We
  trust its UNSAT answers for the bit-vector/array queries. We do **not** check
  its proofs (see gap) -- EXCEPT the one property that is now independently
  proof-checked via the CNF/DRAT path (see layer 4 and "head-sort argmin" below),
  whose UNSAT no longer rests on a single trusted solver.
- **The abstraction in the z3 models** -- `formal/*_z3.py` encode the transition
  relation by hand to match the RTL; we trust that hand-encoding. The RTL-level
  proofs in layer 2 exist precisely to reduce reliance on this.
- **The Hardcaml `Bits` == RTL functor** -- the Hardcaml simulation semantics and
  its Verilog emission are trusted; the RTL==netlist equivalence (layer 3) covers
  only RTL->gate, not Hardcaml->RTL.
- **PDK / standard-cell models** -- timing and the gate-level `.lib`/`.v` cell
  models from the IHP PDK are trusted as given (used by the gate-level sims and
  STA, not by the SMT proofs).
- **The monotone-insert assumption** for the sorted-PIFO proof -- discharged by
  the sequencer contract (`seq.ml` advances `now` by delta>=0), stated as an
  `assume` in the RTL proof and argued, not re-proved, at the SMT layer.

## What is NOT proved / the remaining gaps (honest)

- **External machine-checkable proof certificate (the cake_lpr bar): NOW DONE for
  one key property, drat-trim only; cake_lpr itself still not installed.** This was
  the one distinctive marcosash capability we did not match. It is now closed for
  the cleanest combinational safety property and set up to extend to the rest:

  - **Property proof-checked:** the PIFO head-sort global-head selection,
    `head_key == argmin { hkey[t] : hv[t] }` and `head_valid == |hv`, i.e. the
    global head is the minimum fire-time key over all valid per-thread heads.
    This is the min-tree in `src/pifo_headsort.v:113-125` (min2key + v01/v23/
    k01/k23/head_valid/head_key), transcribed VERBATIM into
    `formal/proofcheck/headmin_miter.v` and mitered against an INDEPENDENT argmin
    characterization (membership + lower bound -- not a second min
    implementation, so the two sides cannot share a bug).
  - **Toolchain (built, versions):** `cadical 3.0.1` (DRAT-logging SAT solver,
    github.com/arminbiere/cadical, `./configure && make`) and `drat-trim` (Heule's
    DRAT proof checker, github.com/marijnheule/drat-trim, `cc drat-trim.c -O2`),
    both built into `/tmp/proofcheck_build` (outside the repo, untrusted-source
    hygiene). yosys 0.62 bit-blasts the miter to AIGER; `yosys-abc`'s `write_cnf`
    produces the DIMACS (937 vars, 4086 clauses).
  - **Result:** cadical returns `s UNSATISFIABLE` (the negated property is
    unsatisfiable => the property holds) and logs a DRAT proof;
    **`drat-trim` independently re-checks that proof and reports `s VERIFIED`**
    (3963/4086 clauses + 9178/18031 lemmas in the unsat core, 0 RAT lemmas). An
    LRAT proof (`headmin.lrat`) is also emitted -- this is exactly the format
    `cake_lpr` consumes, so the pipeline is cake_lpr-ready.
  - **Anti-vacuity teeth:** a deliberately broken mutant miter
    (`headmin_miter_MUTANT.v`, head_key drops the k23 branch) is run through the
    same flow and comes back `s SATISFIABLE` -- proving the UNSAT above is a real
    discharge of a non-trivial obligation, not a vacuous/mis-encoded one.
  - **The honest distinction vs marcosash:** this UNSAT is checked by **drat-trim,
    which is widely trusted but is NOT itself formally verified.** marcosash's
    `cake_lpr` is an **HOL4-verified** LRAT checker (its soundness is machine-proved
    in HOL4), so their certificate rests on a smaller trust base. We could not
    install cake_lpr here (no macOS/Homebrew build; it is CakeML-generated,
    architecture/ABI-specific machine code requiring the full CakeML+HOL4
    bootstrap). So for this property we match the *structure* of their bar
    (bit-blast -> proof-logging solver -> external clausal proof check) and have
    the LRAT ready, but the final checker we ran (drat-trim) is not the
    HOL4-verified one. Running `cake_lpr headmin.cnf headmin.lrat` on a machine
    where it builds would upgrade this to the full HOL4-verified bar with no
    change to the artifacts.
  - **Scope / remaining gap:** only this one combinational property is
    proof-checked so far. The sequential/temporal properties still discharge via
    `yosys-smtbmc` + z3 over bit-vectors+arrays (no clausal proof emitted). The
    remaining step to extend the bar is: unroll/bit-blast each of those UNSAT
    queries to DIMACS and run them through the same cadical->drat-trim(->cake_lpr)
    pipeline.
  - **Reproduce:** `source local-flow/env.sh && bash formal/proofcheck/run_proofcheck.sh`
    (expects cadical+drat-trim built under `$PC`, default `/tmp/proofcheck_build`).
- **Non-interference is RTL-level but partly bounded / partly two-trace-model.**
  The per-cycle *confinement* invariants (a thread inserts only into its owned
  pins; the pin register only changes inside the fired head's mask) are proven
  UNBOUNDED on the real SoC RTL. The "every stored head mask is confined to one
  owner" invariant is proven only BOUNDED (BMC from reset, depth 30) on the RTL
  because it is an invariant over internal PIFO cells not exposed at the SoC
  ports. The full two-trace self-composition (same thread-A program, arbitrary
  thread-B) remains UNBOUNDED only at the **z3 model** level
  (`formal/noninterference_z3.py`), not on the RTL -- a SoC-level RTL miter is
  not reachable at feasible BMC depth given the 32-cycle-per-word SPI loader.
- **src/pifo.v head==cell[0]==min is model + equiv, not native smtbmc.** The
  shipped sorted-shift-register PIFO is a *flattened* generated netlist; its
  internal cell array is not named, so head==min is not directly k-inducible on
  it. We instead prove head==min UNBOUNDED on the clean `src/pifo_headsort.v`
  RTL, prove the sorted model unbounded in `formal/pifo_sorted_z3.py`, and tie
  RTL to netlist with `equiv_induct`.
- **Liveness / progress** is only in the z3 models (`progress_z3.py`,
  `timely_z3.py`); the smtbmc work here is all safety (BMC/k-induction).

## Reproduce

```
source local-flow/env.sh                 # yosys 0.62 + yosys-smtbmc + z3 5.3.3
bash   formal/rtl_smtbmc/run_rtl_proofs.sh   # RTL safety proofs + teeth
yosys  formal/pifo_equiv_synth.ys            # RTL == post-synth netlist (~3 min)
python3 formal/pifo_sorted_z3.py             # model: sorted-PIFO head==min, unbounded
bash   formal/proofcheck/run_proofcheck.sh   # head-sort argmin: CNF->cadical UNSAT->drat-trim VERIFIED
```
