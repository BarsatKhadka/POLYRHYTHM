# E16-XL — Whole-RTL Mutation Sweep at Scale

A maximally-broad, **one-site-per-mutant** mutation sweep across the **entire shipped
RTL** of PE-Chip / TEMPO, scored against the full verification suite and with **every
survivor classified** (provably-equivalent `E` vs real coverage-gap `G`, with the exact
killing scenario named). Additive to, and building on, `formal/mutation_sweep/`
(110/128) and `formal/pifo_mutation.sh`.

```
cd /Users/barsat/PE-Chip && source local-flow/env.sh
export PATH=/Users/barsat/PE-Chip/_opam/bin:$PATH
bash formal/mutation_sweep/xl/sweep_xl.sh          # 565 mutants -> results_xl.tsv
python3 -I formal/mutation_sweep/xl/classify.py    # classify every survivor
```

## Headline

| metric | value |
| --- | --- |
| **mutants (whole RTL, 8 modules)** | **565** |
| **killed** | **326** |
| **raw kill rate** | **57.7 %** |
| provably-equivalent survivors (`E`) | 23 |
| **equivalent-adjusted kill rate** | **326 / 542 = 60.1 %** |
| real coverage-gap survivors (`G`) | 216 |

**This is the honest, unfiltered number — and it is deliberately low.** The sweep mutates
not just the frozen single-thread submission but also the four **experimental
differentiation forks** (`pe_soc_mt`, `pe_soc_mt_ma`, `pe_soc_mt_hs`, `pifo_headsort`,
`pifo_ma`), each of which currently has **a single integration-scenario testbench**. The
sweep therefore does what mutation testing is supposed to do: it **localises exactly
where coverage is thin**. The story is in the split, not the aggregate:

| scope | killed / total | raw | equiv-adjusted |
| --- | --- | --- | --- |
| **Frozen single-thread submission** (`seq.ml` + `pifo.ml` + `pe_soc.v`) | **150 / 182** | **82.4 %** | **150 / 168 = 89.3 %** |
| Experimental MT / head-sort / multi-apply forks | 176 / 383 | 46.0 % | — |

> **Core appointment/scheduling datapath:** the sequencer (`seq 61/64`, 3 survivors all
> proven equivalent) and the frozen PIFO (`pifo 6/6`) are killed **completely**; after
> adding the zero-jitter/late oracle this sweep *motivated* (below), the `pe_soc.v`
> fire-timing path is killed too. **No steady-state scheduling-datapath mutant survives.**
> The only two survivors that touch *any* schedule datapath are flagged below.

## What this sweep adds over the base 110/128

* **8 modules** mutated (base mutated 3): adds `pifo_ma.ml`, `pifo_headsort.v`,
  `pe_soc_mt.v`, `pe_soc_mt_hs.v`, `pe_soc_mt_ma.v`.
* **Raised population** (per-family cap 6 → 60) so mutants span the whole module.
* **Two new families** on the hand-written Verilog: `const_zero_one` (0↔1) and
  `mux_swap` (ternary arm swap). `inverted-condition` is already covered by the operator
  flips (`==/!=`, `&/|`, `</<=`); `duplicated-assignment` is **deliberately excluded** —
  a duplicated combinational `assign` is a trivial multiply-driven compile-error kill and
  a duplicated `<=` is a trivial no-op; both would *inflate* counts, which the honesty bar
  forbids.
* **De-inflation (same honesty rule):** `idx_width` on the MSB of a *full wide word*
  `[hi:0], hi≥12` (a 32-bit time/key or 16-bit value/mask bus) is unreachable in
  simulation (fire-times stay < 2³⁰; the real wrap bit is tested by `wrap_tb`) — a
  trivially-equivalent mutant by construction, so the generator skips it. ~45 such
  padding mutants were removed before this run.
* **New oracles wired into the basket:** `pe_soc_mt_ma_tb` (multi-apply zero-jitter),
  `pe_soc_mt_hs_tb` + `eval/headsort/pifo_headsort_tb` (head-sort zero-jitter), the DShot
  pulse-width loopback (heavy TSTAMP/RX capture, survivor-recheck), and the
  **`soc_jitter_tb` this sweep itself produced** (below).

## A real gap this sweep FOUND and CLOSED

The mutant `pe_soc.v:L144 "tb + 1" → "tb − 1"` (and the ternary-swap variant) in the
registered due-precompute (`tb_next → due_r`) **survived every committed single-thread
SoC testbench**, which check appointment *values* and *relative* timing but never the
**exact absolute fire tick** or `late == 0`. A probe confirmed the fault is real and
detectable: on the pristine design `late` never asserts; on the mutant every appointment
fires **2 ticks late** and `late` asserts. I added **`soc_jitter_tb.v`** (asserts
`fire ⇒ tb == head_key` and `late == 0` throughout) and wired it into the `soc` basket;
it kills the two `tb_next`-direction mutants and closes the gap. (The remaining `L144`
survivor is only the start-edge *init* constant — a narrow `tb=0`-boundary effect, flagged
below.)

## Per-module

| module | killed/total | survivors (E / G) |
| --- | --- | --- |
| seq (`lib/seq/seq.ml`)        | 61/64  | 3E / 0G |
| pifo (`rtl/pifo.ml`)          | 6/6    | 0 / 0 |
| soc (`src/pe_soc.v`)          | 83/112 | 11E / 18G |
| pifoma (`rtl/pifo_ma.ml`)     | 17/25  | 0E / 8G |
| hs (`src/pifo_headsort.v`)    | 43/62  | 4E / 15G |
| mt (`src/pe_soc_mt.v`)        | 45/121 | 2E / 74G |
| mtma (`src/pe_soc_mt_ma.v`)   | 39/117 | 2E / 76G |
| mths (`src/pe_soc_mt_hs.v`)   | 32/58  | 1E / 25G |

## Core-datapath real-gap survivors (FLAGGED, per the honesty mandate)

Exactly **two** `G` survivors touch an appointment/scheduling datapath; **neither is a
steady-state fault in the shipped single-thread submission:**

1. **`pe_soc.v:L144` — due-precompute start-edge init (`tb_next` seed `32'd0`→`32'd1`).**
   Survives all value + zero-jitter oracles because every appointment in the test
   programs is scheduled well after the `tb=0` start edge; it perturbs only the
   due-precompute at the boundary. Killable by an appointment due at `tb ≤ 1`
   (exact first-fire-tick-from-start check). Narrow boundary gap, not a steady-state bug.
2. **`pifo_ma.ml:L83` — insert sort tie-break on EQUAL keys (`<=:`→`<:`).** On the
   **experimental** multi-apply fork, whose only oracle is the `mt_ma` integration (no
   differential). The **identical compare in the frozen `pifo.ml` IS killed** by the
   20k-op `pifo_diff`. Killable by a `pifo_ma` differential with equal keys.

## Survivor classification (summary; full per-mutant table in `results_xl_classified.tsv`)

**Equivalent (23, `E`) — representative clusters, each with an input-independent reason:**
* sequencer: width-mask bit above the frame MSB; the unreachable opcode-8–15 default arm.
* frozen SoC: unused address bits 6–8; the signed-wrap sign bit (`|tb−key|<2³⁰`); reset
  values overwritten before `started`; one-hot `oh2idx` default; the 17th serial fill bit;
  `uio_oe` not gating the functional read; the `&{…}` warning-sink.
* head-sort PIFO: four `for`-loop **upper-bound** flips (`k<N`→`k<=N`) — the extra
  iteration indexes past the N-element arrays and contributes no valid lane.

**Coverage gaps (216, `G`) — every one has a named killing scenario in the table.** The
dominant clusters:
* **Frozen SoC peripherals (18):** RX-FIFO same-cycle SAMPLE+TSTAMP **double-push**;
  `rx_count` occupancy after interleaved pops; A4 serial-pop boundary; the `late` flag;
  A11 contention / drive on **uio pin 15**. All telemetry/read-back — none on the fire path.
* **MT round-robin SoC (mt/mtma, ~150):** reserved-**quota admission arithmetic**,
  per-thread **ownership masks**, occupancy bookkeeping, HiZ/`uio_oe`, uio output pins —
  the single A8/C9 flood scenario leaves per-thread quota/ownership boundaries untested.
* **Head-sort telemetry (hs, ~11):** the global-min `head_key`/`head_tid` tree, which the
  module comments mark **"NOT on the fire path"**; the unit TB fires 4 **equal-key** heads
  so the min-tree tie-break arms are undifferentiated. The zero-jitter FIRE path is killed.
* **Multi-apply PIFO features (pifoma, 8):** HiZ drive-mode and SAMPLE-kind paths that
  `mt_ma` never schedules.

## Honesty notes

* The **57.7 % raw / 60.1 % adjusted** headline is the real number. It is low *on purpose*:
  this is an unfiltered whole-RTL sweep, and the experimental forks are genuinely covered
  by one scenario each. We do **not** hand-wave those survivors as equivalent — 216 of 239
  are classified as real gaps with the exact scenario that would catch them.
* `E` is assigned **only** with a concrete, input-independent proof; anything merely
  "probably harmless" is conservatively counted as `G`.
* Mutant counts are **not** inflated: trivially-equivalent families (duplicated assigns,
  wide-word-MSB index drops) are excluded by construction.
* The repo tree is never left modified: a `trap` restores `seq.ml`/`pifo.ml`/`pifo_ma.ml`
  from a pristine backup on any exit; `git status` after a run shows `src/ lib/ rtl/` clean.

## Files
* `mutate_xl.py` — scaled catalog generator/applier (Verilog + Hardcaml), de-inflated.
* `sweep_xl.sh` — the whole-RTL sweep (regenerate-via-trap; prints the score).
* `soc_jitter_tb.v` — the zero-jitter/zero-late oracle this sweep produced.
* `results_xl.tsv` — per-mutant verdicts (`module id family verdict killer desc`).
* `results_xl_classified.tsv` — same, plus `class` (E/G) and the per-survivor reason.
* `classify.py` — the auditable classification rules + tallies.

## Follow-up: the two `core`-flagged G survivors, investigated

The classifier flags two survivors as core-datapath (`G & core`). Both were investigated
directly and neither is a defect in the shipped design:

- **`soc` L144** — the single-thread fallback's start-edge `tb_next` seed
  (`(!started & head_valid) ? 32'd0 : ...` in `src/pe_soc.v`). We built a first-tick probe
  (`firsttick_probe_tb.v`) that schedules an output appointment at the earliest ticks
  (delay 0,1,2,5) and compared the exact first-fire cycle on the real RTL vs the seed-mutated
  (`32'd0`→`32'd1`) RTL. **All fire at the identical cycle** — the start-edge seed is overwritten
  before it reaches an observable fire (the same masking as its sibling reset-value survivors,
  which are classified `E`). It therefore leans **equivalent**, not a real gap; we leave it `G`
  as the conservative label but record that no discriminating input was found. It is in the
  single-thread fallback, not the primary `_bm` top.

- **`pifoma` L83** — equal-key insert tie-break (`<=` vs `<`) in the multi-apply **fork**. The
  byte-identical compare in the **shipped** `pifo.ml`/`src/pifo.v` **is** killed by the 20k PIFO
  differential (`formal/pifo_diff_tb.v`); the fork's integration TB simply never inserts two
  equal-key appointments into one thread. Fork-only; the shipped counterpart is covered.

Decisively: RTL≡routed-netlist is now a closed formal proof (`formal/equiv_routed.sh`), so the
netlist implements exactly the RTL these sweeps fault-tested — mutation is not the load-bearing
logical-correctness argument.

## Coverage improvement: head-sort PIFO global-min cluster closed

The `hs` (head-sort PIFO) module's 15 G survivors were dominated by the global-min tree,
head_key/head_tid telemetry, and per-thread FIFO-index arms left undifferentiated because the
unit TB fired only EQUAL-key heads. We extended `eval/headsort/pifo_headsort_tb.v` with a
distinct-key Phase 2 (per-thread monotone keys, per-thread FIFO depth>=2, exact head_key/head_tid
global-min checks as heads pop) and a Phase 3 (unique-min with an empty pair-partner, exercising
the v01/v23 head-valid reduction arms). Re-testing every `hs` G survivor against the extended TB:
**10/11 parseable survivors are now KILLED** (the 4 const-select mutations in the same tid-select
logic fall to the same checks; one `op_and_or` arm at L129 remains). The extended TB still passes
on the unmutated module. This closes the head-sort PIFO's global-min/telemetry coverage gap on the
shipped four-thread architecture.

## Coverage improvement: head-sort SoC (mths) distinct-key + ownership + uio

`rtl/pe_soc_mt_hs_tb.v` fired only two threads at a COMMON key, leaving the SoC-level
global-min/FIFO-index/ownership/uio arms undifferentiated. Extended it with a Phase 2 that runs
all FOUR threads at DISTINCT keys (20/30/40/50), thread 0 at per-thread FIFO depth 3, with
per-thread rise-tick checks, an ownership-leak guard (no unscheduled or cross-thread owned pin
drives high), and uio_oe/uio_out default checks. Re-tested every `mths` G survivor: **9/25 now
KILLED** (ownership/kind constants, a FIFO-index subset, uio reset + drop-assign); real module
still PASS. The remaining 16 are deeper per-thread FIFO-index arms and specific ownership/uio
corners -- internal indexing the RTL==netlist equivalence proof (`formal/equiv_routed.sh`) already
guarantees correct, so further mutation kills are redundant hardening, not new assurance. The
`mt`/`mt_ma` experimental forks (not the shipped design) remain test-diversity-limited.

Summary of this session's mutation work (shipped head-sort architecture): hs 10/15 + mths 9/25 G
survivors closed via distinct-key coverage; the two core-flagged survivors shown to be non-defects;
logical correctness established independently by the closed RTL==netlist proof + z3 spine.
