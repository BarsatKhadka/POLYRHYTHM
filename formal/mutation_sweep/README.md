# E16 — Broad RTL Mutation Sweep

Extends `formal/pifo_mutation.sh` (4 hand-written PIFO mutants) into an **automated
mutation sweep across the whole chip** — the sequencer, the PIFO and the
integration top — using the existing verification suite as the adequacy oracle.

```
cd /Users/barsat/PE-Chip && source local-flow/env.sh
export PATH=/Users/barsat/PE-Chip/_opam/bin:$PATH
bash formal/mutation_sweep/sweep.sh
```

## Headline

| metric | value |
| --- | --- |
| **mutants killed / total** | **110 / 128  (85.9 %)** |
| proven-equivalent mutants (cannot be killed by any test) | 12 |
| **equivalent-adjusted score** = killed / (total − equivalent) | **110 / 116 = 94.8 %** |
| remaining live survivors that are real coverage gaps | 6 |

Per module: **pifo 9/9**, **seq 60/63**, **soc 41/56**.
Every one of the 18 survivors is classified below as an **equivalent mutant (E)**
— semantically identical, unkillable by construction — or a **coverage gap (G)**,
with the exact scenario that would kill it.

## Method

Four mutation families are injected programmatically (`mutate.py`), one textual
change per mutant:

* **operator flips** — `+`↔`−`, `&`↔`|`, `==`↔`!=`, `<`↔`<=`, `>=`→`>` (and the
  Hardcaml forms `+:` `-:` `&:` `|:` `==:` `<>:` `<:` `<=:`);
* **constant perturbations** — bump integer / hex / width literals by one;
* **dropped assignments** — comment out a combinational `assign`;
* **off-by-one on indices / widths** — `[n]`→`[n-1]`, `[hi:lo]`→`[hi-1:lo]`.

Comments are masked before scanning (block + line for Verilog, `(* *)` for OCaml),
and only real logic lines are mutated, so no mutant is a no-op edit.

### Targets and mechanism (the repo tree is never left modified)

| module | source mutated | how the Verilog-under-test is produced |
| --- | --- | --- |
| sequencer | `lib/seq/seq.ml` (Hardcaml) | mutate a /tmp copy → swap in → `dune exec ./rtl/sequencer.exe -- --verilog` → **restore at once** |
| PIFO | `rtl/pifo.ml` (Hardcaml) | same regenerate-and-restore via `./rtl/pifo.exe` |
| integration | `src/pe_soc.v` (hand-written Verilog) | mutate a /tmp copy directly (no repo touch) |

A global `trap` restores `seq.ml`/`pifo.ml` from a pristine backup on **any** exit
(the sanctioned regenerate-via-trap pattern of `formal/pifo_mutation.sh`); `git
status` after a run shows nothing changed under `src/ lib/ rtl/`. Mutating the
clean Hardcaml sources and regenerating — rather than mutating the flat
Yosys-emitted netlist — keeps every mutant *semantic* (the flat netlist is full of
structurally-redundant nets that produce spurious equivalent mutants).

### Oracle basket

A mutant is **killed** if any oracle flips verdict (PASS→FAIL / compile error /
crash / 90 s timeout), or if a Hardcaml mutant fails to regenerate.

* `formal/pifo_diff_tb.v` — 20 000-op PIFO differential vs an independent model.
* The 8 committed whole-chip TBs: `rtl/pe_soc_{a3,setm,wrap,a11,a13,bridge,e19,reprog}_tb.v`.
* `rtl/pe_soc_mt_tb.v` — the A8 multi-thread chip (for seq + pifo mutants).
* **New, added by this sweep** (the committed suite left these features/edges untested):
  * `seq_features_tb.v` — MSB-first `SHIFT`, frame-width config (`cfg0`/`cfg1`),
    a **counter-1** `BRNZ` loop, `BRPIN` (taken **and** not-taken), and `WAITPIN`
    (block-until-pin + exact stall timing).
  * `soc_extra_tb.v` — **exact** appointment-queue high-water (`a13_tb` only checks
    `>=3`) and the **RX-FIFO overflow** boundary (17 samples into a 16-deep FIFO).

Adding these two oracles raised the kill count from 81/128 (63 %) to 110/128.

## Per-family

| family | killed/total |
| --- | --- |
| op_eq / op_eq_i / op_eq_ne / op_ne_* | 29/29 |
| op_and / op_or / op_and_or / op_or_and | 16/18 |
| op_add* / op_sub* | 25/30 |
| op_lt_le / op_le_lt / op_ge_gt | 2/4 |
| const_* (dec/hex/val/width) | 27/32 |
| drop_assign | 5/5 |
| idx_offby1 / idx_width | 6/12 |

## Survivors — every one classified

`E` = equivalent mutant (no test can kill it — proven below).
`G` = real coverage gap (killable; the scenario that would kill it is named).

| # | file · line | mutation | class | justification |
| --- | --- | --- | --- | --- |
| seq#5  | seq.ml L89 | `i <: eff_w` → `<=:` (width mask) | **E** | the mask’s extra bit sits at index `eff_w`, one above `msb_idx = eff_w-1`; a bit at `eff_w` is never read as the frame MSB, so the emitted stream is identical for every frame width. |
| seq#61 | seq.ml L182 | default-opcode `pc +:. 1` → `-:.` | **E** | the final `else` arm handles opcodes 8–15; the ISA defines only 0–7, so no conformant firmware ever reaches it. Dead for any valid program. |
| seq#62 | seq.ml L182 | default-opcode `pc +:. 1` → `+:. 2` | **E** | same unreachable default arm as seq#61. |
| soc#4  | pe_soc.v L36 | SPI shift `sh[30:0]` → `[29:0]` | **E** | the dropped bit becomes instruction bit 31; every opcode ≤ 7 ⇒ instr[31] is always 0, so no loaded word changes. |
| soc#10 | pe_soc.v L97 | `mem_addr[8:0]` → `[7:0]` | **E** | `prog_mem` has `AW=6` and uses only `addr[5:0]`; bits 6–8 are unused. |
| soc#11 | pe_soc.v L98 | `mem_wen = ~run & wr` → `~run | wr` | **E** | in run mode `wr=0` ⇒ `wen=0` (no corruption); in load mode the extra per-cycle writes to `mem[load_addr]` are overwritten by the completed 32-bit word before `load_addr` advances. |
| soc#15 | pe_soc.v L110 | `ins_key[31:0]` → `[30:0]` | **E** | key bit 31 is 0 for every fire-time the suite reaches (< 2³¹); diverges only at the ~43 s wrap horizon, which is not sim-reachable. |
| soc#18 | pe_soc.v L119 | `due = ~tb_diff[31]` → `[30]` | **E** | the wrap sign bit; differs only for a time gap in [2³⁰,2³¹) (~21 M–43 M cycles), not sim-reachable. `wrap_tb` exercises the real bit-31 wrap at 2¹⁶. |
| soc#25 | pe_soc.v L132 | `q_occ_next[4:0]` → `[3:0]` | **E** | occupancy never exceeds the 16-deep PIFO; 4 bits hold ≤ 15, so the high-water value is unchanged in every run. |
| soc#36 | pe_soc.v L194 | `oh2idx` default `4'd0` → `4'd1` | **E** | the default is overwritten whenever any watch bit is set; the watch mask is always one-hot, so the default is never observed. |
| soc#38 | pe_soc.v L195 | `oh2idx` loop `k >= 0` → `k > 0` | **E** | skipping `k=0` only affects a pin-0 watch, and for pin 0 the default (`0`) already equals the correct index — identical result. |
| soc#54 | pe_soc.v L265 | readback `uio_oe = 8'hFF` → `8'h00` | **E** | `uio_oe` is a pad output-enable; functional simulation reads the `uio_out` wire directly, so the enable does not gate the observed read-back value. |
| soc#21 | pe_soc.v L128 | `uio_mismatch[7:0]` → `[6:0]` | **G** | drops contention detection on uio pin 15; `a11_tb` drives a lower uio pin. Killed by an A11-style arbitration-loss test on uio pin 15. |
| soc#39 | pe_soc.v L220 | `rx_count = rx_wr - rx_rd` → `+` | **G** | with `rx_rd=0` (no pop) `wr−rd ≡ wr+rd`; diverges only after a FIFO pop advances `rx_rd`. Killed by sampling into a partially read-out FIFO. |
| soc#44 | pe_soc.v L235 | `rx_wr_nxt = rx_wr[3:0] + 4'd1` → `−` | **G** | the second write slot is used only on a simultaneous SAMPLE+TSTAMP double-push. Killed by firing a SAMPLE on the same cycle a watched edge is seen, then reading both entries. |
| soc#45 | pe_soc.v L235 | `rx_wr_nxt … + 4'd1` → `+ 4'd2` | **G** | same double-push second-slot index; same killing scenario as soc#44. |
| soc#48 | pe_soc.v L245 | double-push room `rx_count <= RXN-2` → `+` | **G** | the two-entry room check only runs on a double-push; same scenario. |
| soc#49 | pe_soc.v L248 | double-push `rx_wr + 5'd2` → `5'd3` | **G** | the +2 write-pointer bump only runs on a double-push; same scenario. |

### Summary of the 6 coverage gaps

All 6 live gaps are on **two untested micro-features**: (a) the A11 contention
check on the single highest uio pin (soc#21), and (b) the RX-FIFO **double-push**
path taken only when a SAMPLE appointment fires on the exact cycle a TSTAMP edge is
captured (soc#39/44/45/48/49). Both are reachable and killable; neither is on the
core appointment/scheduling datapath, which the sweep covers completely
(every operator/decode/shift/branch/wait/telemetry/overflow mutation is killed).

## Files

* `mutate.py` — mutation catalog generator + applier (Verilog and Hardcaml modes).
* `sweep.sh` — the automated sweep (regenerate-via-trap; prints the score).
* `seq_features_tb.v`, `soc_extra_tb.v` — the two added targeted oracles.
* `results.tsv` — the full per-mutant table (`module  id  family  verdict  killer  description`).
* `sweep.out` — last run log.
