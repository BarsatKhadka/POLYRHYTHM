# SymbiYosys unbounded proofs on the generated RTL (E1 / E2 / E4)

Formal proofs of the appointment-queue safety/liveness clauses directly on the
**generated gate-ish RTL** (`src/pifo.v`, `src/sequencer.v`), via non-invasive
wrappers.

> **Re-traced for the registered-head pipeline (current `src/pifo.v`).** The
> min-select tree now computes its winner **combinationally over an
> "effective-valid" set** that masks the slot being popped this cycle,
> `eff_valid[i] = valid[i] & ~(pop & head_valid_reg & head_idx_reg==i)`, and
> **latches** that winner into the head registers. So the min-select
> *correctness* lives on the **pre-register combinational** nets `best_*`
> (unchanged by the pipeline), and the head outputs are just `$past(best_*)`
> modulo clear. The wrapper (`pifo_fv.sv`) and the `expose` list in `pifo.sby`
> were re-traced accordingly; the old combinational head invariants
> (`head_key==min(valid)`, `head_valid==any_valid`, `head_valid==(occ!=0)`) are
> gone, replaced by a MINSEL lemma on `best_*` and STRUCT `head==$past(best)`
> register relations. See `pifo_fv.sv` header for the full net-name map.
>
> **Net-name map (re-traced on the current netlist), traced from the insert
> enables `insert & free_idx==i` (ins_key mux / valid set) and the pop masks:**
>
> | slot | valid[i] | key[i] | | slot | valid[i] | key[i] |
> |----|------|------|--|----|------|------|
> | 0 | `_124` | `_416` | | 8  | `_163` | `_536` |
> | 1 | `_128` | `_413` | | 9  | `_168` | `_533` |
> | 2 | `_133` | `_440` | | 10 | `_173` | `_560` |
> | 3 | `_138` | `_437` | | 11 | `_178` | `_557` |
> | 4 | `_143` | `_472` | | 12 | `_183` | `_592` |
> | 5 | `_148` | `_469` | | 13 | `_188` | `_589` |
> | 6 | `_153` | `_496` | | 14 | `_193` | `_616` |
> | 7 | `_158` | `_493` | | 15 | `_198` | `_613` |
>
> combinational `best_valid=_1001`, `best_key=_79`, `best_idx=_675`; registered
> `head_idx_reg=_398` (and `head_valid=_394`, `head_key=_887` are already ports).
> The old map (`valid[0]=_117 ... best_idx=_566`) no longer applies.

`src/` is **not** modified: internal nets are lifted to observable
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
| `pifo.sby inv` | pifo_fv.sv | `prove` depth 16 / smtbmc z3 | **UNBOUNDED** (k-induction) | **PASS** |
| `pifo.sby trans` | pifo_fv.sv (`-DTRANS`) | `bmc` depth 40 / smtbmc z3 | **bounded** (BMC, depth 40) | **PASS** |
| `pifo.sby minsel` | pifo_fv.sv (`-DMINSEL`) | `prove` / smtbmc z3 | (netlist attempt) | **open** (E6: basecase pass, induction step does not return) |
| `sequencer_witness.sby` | sequencer_fv.sv (`-DWITNESS`) | `bmc` / smtbmc z3 | reachability witness | FAIL+trace (expected) |
| `pifo_witness.sby` | pifo_fv.sv (`-DWITNESS`) | `bmc` / smtbmc z3 | reachability witness | **stale** -- needs re-trace (see note) |

> **`pifo_witness.sby` is stale and NOT yet re-traced.** Its `[script]` still
> `expose`s the old net names (`_117 ... _566`), so with the re-traced
> `pifo_fv.sv` it errors at elaboration (`port '_398' not found`). The fix is
> purely mechanical -- replace its three `expose` lines with the identical four
> lines now in `pifo.sby` -- but `pifo_witness.sby` was outside the edit scope
> of this re-trace task, so it is left untouched and flagged here. The `inv` /
> `trans` proofs (the headline results) do not depend on it.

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
- **Structural invariants: UNBOUNDED `prove` (PASS, `inv`).** Under the
  registered-head pipeline these are (a) the register relations
  `head_valid == $past(best_valid)`, `head_key == $past(best_key)`,
  `head_idx_reg == $past(best_idx)` (all modulo the synchronous clear), and
  (b) the key-independent `occupancy in [0,16]` and `free_found == ~full`.
  Proved by k-induction at **depth 16** (the `$past` register relations need a
  window long enough to constrain the induction-start `$past`), with the
  MINSEL min-select lemma assumed.
- **Min-select (combinational `best_key == minimum eff_valid key`, `best_idx`
  points at an `eff_valid` slot, `best_key == key[best_idx]`, `best_valid ==
  |eff_valid`): assumed lemma — see E6 below.** `eff_valid` is the valid set the
  tree minimises over, masking the slot being popped this cycle.
- **Insert/pop occupancy delta + no-overflow: BOUNDED** (`trans`, depth 40):
  insert into a free slot adds exactly one; a full, un-popped queue stays full
  at occupancy 16.

### E1 — timely delivery / pop → progress
- **PIFO: BOUNDED** (`trans`, depth 40): a popped valid head is actually removed
  (`occ` decremented by one, the **registered** head slot `vbits[$past(hidx)]`
  cleared) — progress toward firing. Under the pipeline `pop` clears the slot
  named by the registered head index `_398`, not the combinational best.
- Sequencer-side timeliness (phase/pc progress toward firing) is covered by the
  **unbounded** sequencer `prove`.

## Min-select lemma (E6) — needed, and why it is *assumed*

Yes, the **min-select-correctness lemma was required**, and it ties directly to
the documented-hard **E6** case (full 16-entry PIFO unbounded induction).

- The lemma now lives on the **combinational** winner (pre-register), unchanged
  by the pipeline: `a_best_is_min` (`best_key <= every eff_valid key`),
  `a_best_slot_valid` (`eff_valid[best_idx]`), `a_best_key_matches`
  (`best_key == key[best_idx]`), and `a_best_valid_iff_any`
  (`best_valid == |eff_valid`) — the correctness of the combinational 16-way
  argmin tree over 32-bit keys.
- It is **already proved all-states** in **`formal/minsel_z3.py`** (unsat =>
  correct for all inputs; cross-checked passing).
- On the netlist it is **E6-hard for z3**: asserting it (the `minsel` task,
  `-DMINSEL`), the `mode prove` **basecase passes**, but the **induction step
  does not return** (confirmed: `basecase pass`, induction stuck on "waiting
  for solver" well past a minute — terminated). The same wall blocks a plain
  deep BMC of the min-select assertion.
- It is therefore carried as an **assumed lemma** (`assume`) in `inv` and
  `trans`, exactly as instructed. Once assumed, the dependent obligations are
  cheap: `inv` closes **unbounded** (k-induction, depth 16, ~5 s), and `trans`
  BMC runs to **depth 40** in under two minutes.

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
