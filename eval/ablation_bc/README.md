# Ablation: is the head-sort global sorter vestigial once multi-apply fires per-thread?

Same yosys -> sg13g2 flow as eval/baseline_timers / eval/scaling. Scheduling-fabric area,
typ corner. Reproduce: `source local-flow/env.sh && bash eval/ablation_bc/measure.sh`.

| Arch | design | fabric area (um2) | jitter | shareable lookahead | fire/cyc |
|---|---|---:|---|---|---|
| A | shared 16-entry PIFO, single fire (src/pifo.v) | 125,342 | bounded (QF=13) | yes (1 thread can use 16) | 1 |
| C | head-sort, fixed 4/thread FIFO + multi-apply (eval/headsort) | 97,771 | **zero** | no (cap 4/thread) | 4 |
| B_nosort | C minus the global 4-head telemetry sort | **89,693** | **zero** | no (cap 4/thread) | 4 |
| B_shared | shared dynamic 16-pool (linked-list) + per-thread due + multi-apply | 129,273 | **zero** | **yes** (1 thread can use 16) | 4 |

## Verdict
1. **The global head-sorter is mostly vestigial for FIRING** (reviewer correct): firing is already
   per-thread-independent (multi-apply of disjoint due heads). The 4-head min only produces global
   next-due/late **telemetry**, not on the fire path. Removing it (C -> B_nosort) saves ~8.1k um2 (8%).
   Keep it only if the global next-deadline telemetry is wanted; else B_nosort is the leaner zero-jitter core.
2. **B (per-thread independent + SHARED dynamic storage) does NOT beat C.** B_shared is 129k -- 32% LARGER
   than C and larger even than the single-fire shared PIFO (A). The dynamic allocator (free-pool bitmap +
   per-thread linked lists + 4x16:1 head muxes over the 68-bit entries) costs more than C's fixed circular
   FIFOs. So the sorter was not the thing to remove -- the cheapness of C comes from the FIXED per-thread
   partitioning, not from any global structure.
3. **The real, honest tradeoff:** C/B_nosort are cheap zero-jitter because they FIX 4 slots/thread, which
   SACRIFICES shareable lookahead (one busy thread cannot borrow idle threads' slots). Restoring shareable
   depth with zero jitter (B_shared) is the MOST expensive option. So:
   - cheapest zero-jitter, no deep single-thread lookahead: **B_nosort (90k) / C (98k)**
   - shareable deep lookahead + zero jitter: **B_shared (129k)**
   - shareable deep lookahead, bounded jitter: **A (125k)**
   The head-sort C is justified as the area-optimal ZERO-JITTER point, at the deliberate cost of per-thread
   lookahead depth; its only semi-vestigial part is the ~8k telemetry sorter (droppable -> B_nosort).
