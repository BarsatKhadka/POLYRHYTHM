# SymbiYosys unbounded proofs on the generated RTL (E1 / E2 / E4)

Formal proofs of the appointment-queue safety/liveness clauses directly on the
**generated gate-ish RTL** (`src/pifo.v`, `src/sequencer.v`), via non-invasive
wrappers. `src/` is **not** modified: internal nets are lifted to observable
ports with the Yosys `expose` command inside each `.sby` script (the
open-source Yosys frontend honours neither SystemVerilog `bind` nor
hierarchical value references, so a `dut._53`-style reference silently becomes a
floating implicit wire — that was the original `sequencer_bmc` "FAIL with no
trace" bug, now fixed by exposing `_53`/`_118`).

Run (after `source local-flow/env.sh`), e.g.:

```
sby -f sequencer.sby prove      # unbounded
sby -f pifo.sby inv             # unbounded
sby -f pifo.sby trans           # bounded BMC
```

## Solver situation

| solver | status | notes |
|--------|--------|-------|
| **z3** (5.3.3, `~/.local/bin/z3`) | **present** | prove/induction-capable via `yosys-smtbmc -s z3` |
| yices / yices-smt2 | absent | — |
| boolector | absent | — |

`sby`'s `abc` engines (`abc bmc3` bounded, `abc pdr` unbounded) run at the AIG
level, **but** `abc`'s trace extraction (`aigsmt`) defaults to **yices**, which
is not installed — so on any `abc` FAIL the trace step errors out
("Could not determine aigsmt status"). All tasks therefore use **`smtbmc z3`**,
which does both `mode bmc` (bounded) **and `mode prove` (temporal
k-induction = unbounded)** and emits traces directly. Unbounded `prove` is used
wherever it closes.

## Results

| task | file | mode / engine | strength | result |
|------|------|---------------|----------|--------|
| `sequencer.sby prove` | sequencer_fv.sv | `prove` / smtbmc z3 | **UNBOUNDED** (k-induction) | **PASS** |
| `sequencer.sby bmc` | sequencer_fv.sv | `bmc` depth 40 / smtbmc z3 | bounded (cross-check) | **PASS** |
| `pifo.sby inv` | pifo_fv.sv | `prove` depth 1 / smtbmc z3 | **UNBOUNDED** (k-induction) | **PASS** |
| `pifo.sby trans` | pifo_fv.sv (`-DTRANS`) | `bmc` depth 40 / smtbmc z3 | **bounded** (BMC, depth 40) | **PASS** |
| `pifo.sby minsel` | pifo_fv.sv (`-DMINSEL`) | `prove` / smtbmc z3 | (netlist attempt) | **open** (E6) |
| `sequencer_witness.sby` | sequencer_fv.sv (`-DWITNESS`) | `bmc` / smtbmc z3 | reachability witness | FAIL+trace (expected) |
| `pifo_witness.sby` | pifo_fv.sv (`-DWITNESS`) | `bmc` / smtbmc z3 | reachability witness | FAIL+trace (expected) |

## What closed unbounded vs bounded (per clause)

### E4 — progress / no-livelock
- **Sequencer side: UNBOUNDED `prove` (PASS).** `fetch_phase` toggles every
  cycle (execute phase recurs within 2 cycles); `stalled` is only ever raised in
  the execute phase; LOAD/SETC/BRNZ never stall; `pc` strictly advances on an
  executed non-stalling LOAD. Holds for all reachable states by k-induction.
- **PIFO side (progress-or-legitimately-blocked): BOUNDED** (`trans`, depth 40):
  a refused insert implies the queue was full, a refused pop implies it was
  empty.

### E2 — queue correctness
- **Occupancy / structural invariants: UNBOUNDED `prove` (PASS, `inv`).**
  `head_valid == any_valid`, occupancy in `[0,16]`, `head_valid <=> occ != 0`,
  `free_found == ~full`. These are key-independent and, given the min-select
  lemma, are 1-inductive (close at depth 1).
- **Min-select (`head_key == minimum valid key`, and `best_idx` points at a
  valid slot): assumed lemma — see E6 below.**
- **Insert/pop occupancy delta + no-overflow: BOUNDED** (`trans`, depth 40):
  insert into a free slot adds exactly one; a full, un-popped queue stays full
  at occupancy 16.

### E1 — timely delivery / pop → progress
- **PIFO: BOUNDED** (`trans`, depth 40): a popped valid head is actually removed
  (`occ` decremented by one, the head slot's valid bit cleared) — progress
  toward firing.
- Sequencer-side timeliness (phase/pc progress toward firing) is covered by the
  **unbounded** sequencer `prove`.

## Min-select lemma (E6) — needed, and why it is *assumed*

Yes, the **min-select-correctness lemma was required**, and it ties directly to
the documented-hard **E6** case (full 16-entry PIFO unbounded induction).

- The lemma is `a_head_is_min` (head is the minimum valid key) + `a_head_slot_valid`
  (`best_idx` points at a valid slot) — the correctness of the combinational
  16-way argmin tree over 32-bit keys.
- It is **already proved all-states** in **`formal/minsel_z3.py`** (N=16, W=32).
- On the netlist it is **E6-hard for z3**: asserting it, the `mode prove`
  *basecase* is trivial at the empty-queue reset state (min-select is vacuous
  when `any_valid==0`) and is 1-inductive in principle, but the **induction
  step** — the 2-frame "min-select is preserved across a transition that may
  insert a fresh symbolic 32-bit key" UNSAT — **does not return** with z3
  (confirmed by the `minsel` task: basecase `pass`, induction hangs > several
  minutes). The same wall blocks a plain deep BMC of the min-select assertion
  (z3 stalls from step 2 onward).
- It is therefore carried as an **assumed lemma** (`assume`) in `inv` and
  `trans`, exactly as instructed. Once assumed, the dependent obligations are
  cheap: `inv` closes **unbounded** at depth 1, and `trans` BMC runs to
  **depth 40** in a couple of minutes (vs. not getting past step 2 when
  min-select is asserted).

### Why the transition properties are bounded, not unbounded
Even with min-select + the structural invariants assumed, the E1/E2-delta/E4
transition properties are **not k-inductive at any tractable k**: their
induction counterexamples live in unreachable pre-states that require a full
reachable-state invariant over the **free-slot index / control FSM**, which is
not exposed. They are reported honestly as a **bounded BMC result (depth 40)**
from the empty-queue reset state.

## Proof-discipline notes
- `f_past_valid`: a registered `reg f_past_valid = 1'b0;
  always @(posedge clk) f_past_valid <= 1'b1;` whose init **0 is preserved**
  (it is not a DUT register and is never freed). `$past(...)`-based assertions
  are gated on `f_past_valid && !$past(clear)`.
- DUT registers are symbolic-init via the standard `formalff -ff2anyinit` prep
  (key/mode regs are `$anyinit`); the per-slot valid regs carry their init-0
  (empty-queue) reset value, so the proofs run from the real reset state.
- `src/pifo.v` / `src/sequencer.v` and the rest of `src`/`lib`/`rtl` are **not**
  modified — only `formal/sby/`.
