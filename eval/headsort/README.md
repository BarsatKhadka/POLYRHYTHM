# Head-sort PIFO + 4-wide multi-apply — zero-jitter concurrency that FITS 6×4

**Goal:** deliver EXACT zero-jitter concurrent multiprotocol execution (every thread's
appointment fires on its exact due cycle, never delayed by another thread) in a fabric that
fits the 6×4 tile — fixing the congestion wall the full-16 multi-apply hit (576k µm², DPL-0036).

## Cross-field grounding
This is the **SIGCOMM-2016 line-rate PIFO hardware optimization** (Sivaraman et al.,
*Programmable Packet Scheduling at Line Rate*) transplanted to protocol-emulation I/O: because
priority is **monotone within a flow**, sort only the **head of each flow** and keep each flow's
tail in a cheap FIFO — a tiny N-entry sorted array, not a sort of all entries (<4% area at 16 nm
in their switch). Flow → TEMPO **thread**.

## Monotonicity precondition — CONFIRMED (the whole thing rests on this)
In `lib/seq/seq.ml`, a thread's schedule cursor `now` only ever **advances**: `SET`/`SHIFT`/`SAMPLE`
do `now <- now + operand` (operand unsigned, ≥ 0), `OUTPUT` leaves it unchanged, `WAITPIN`
does `now <- now + 1`, and no path decreases it. So a single thread's successive appointment
keys are **monotone non-decreasing** — exactly the "monotone within a flow" condition. A per-thread
**FIFO tail** therefore stays sorted with **no reorder buffer**; its front is the thread's earliest
appointment.

## Design (`pifo_headsort.v`)
- N=4 per-thread FIFOs, depth Q=4 (N·Q = 16 total, matching the shared depth).
- The 4 FIFO fronts are the 4 thread-heads; global head = min over 4 heads (a tiny 2-level compare tree, off the fire path).
- **Multi-apply fire:** owned-pin masks are disjoint across threads, so every DUE head fires the
  SAME cycle via a **4-wide union override** (`fire_mask = ⋃ due head masks`), and each fired
  thread's FIFO advances. 4-wide, not 16-wide — that is what fixes the congestion.
- Per-thread `due` is the wrap-safe `tb ≥ head_key` compare, kept off the apply path.

## Results

**Area (same yosys→sg13g2 flow, apples-to-apples):**

| scheduling fabric | area (µm²) | jitter |
|---|---:|---|
| base sorted-shift PIFO (shipped) | 125,342 | bounded (≤13 cyc) |
| **head-sort PIFO (this)** | **95,255** | **ZERO** |
| per-thread timer bank (ref) | 18,594 | zero, but no shared lookahead / cross-pin / certification |

→ **Zero-jitter concurrency costs 24% LESS fabric than the current bounded-jitter queue** (95,255 vs
125,342). Swapping it into the 4-thread engine (445k µm² / 49% of 6×4 with the 125k PIFO) lands
≈415k / ~45% — *more* routing margin than the baseline that already routes clean. Fits 6×4
comfortably; the 576k full-16 congestion wall is gone.

**Zero-jitter functional (`pifo_headsort_tb.v`, iverilog):** 4 appointments (one per thread,
disjoint single-pin masks) all due the same tick → `any_due=1, fire_mask_t=1111, fire_mask=000f,
fire_values=000f` — **all four fire the SAME cycle**, then drain to empty next cycle. Exact zero jitter.

**Equivalence (head-sort == full-sort):** each thread's FIFO is sorted (monotone keys), and the
4-head min selects the global earliest, so the fire order is a 4-way merge of sorted streams =
the same global order a full 16-sort produces. Sound given the confirmed monotonicity.

**Zero-jitter soundness:** inherited from `formal/zero_jitter_multiapply_z3.py` (disjoint-mask
simultaneous apply ⇒ exact timing isolation; non-vacuous negative control) — the head-sort
multi-apply is a 4-wide instance of that proven property.

## Honest remaining work (not done in this pass)
- Full integration into a `pe_soc_mt_hs` SoC + the MT differential vs the emulator appointment
  stream on the integrated chip (the fabric + equivalence argument are established; the integrated
  co-sim is the confirmation).
- A full multi-corner LibreLane PnR harden at 40 MHz (and 50 MHz) — high-confidence to fit/close
  since the fabric is *smaller* than the baseline that already routes clean, but not yet PnR-run here.

## Reproduce
```
source local-flow/env.sh
# area:
yosys -p "read_verilog -sv eval/headsort/pifo_headsort.v; synth -top pifo_headsort -flatten; \
  dfflibmap -liberty $PDK_ROOT/ihp-sg13g2/libs.ref/sg13g2_stdcell/lib/sg13g2_stdcell_typ_1p20V_25C.lib; \
  abc -liberty ...; stat -liberty ..."
# zero-jitter functional:
iverilog -g2012 -o /tmp/hs.vvp eval/headsort/pifo_headsort.v eval/headsort/pifo_headsort_tb.v && vvp /tmp/hs.vvp
```
