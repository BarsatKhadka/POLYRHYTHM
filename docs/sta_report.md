# Post-route / static timing report (checklist F3) — CORRECTED

This file previously asserted the routed STA passed at all three corners. That was
wrong. Below are the **actual** post-PnR numbers, read from the GDS artifact.

## Authoritative: post-PnR routed STA (LibreLane/OpenROAD `55-openroad-stapostpnr`)
Source: the gds artifact, `GDS_logs/runs/.../55-openroad-stapostpnr/<corner>/` and the
`timing__setup__wns__corner:*` / `timing__hold__wns__corner:*` metrics. These are the
**routed** netlist with extracted parasitics (`54-openroad-rcx`), the real sign-off STA.

| Corner (V, T) | Setup WNS | Setup TNS | Hold WNS | Verdict @50 MHz |
|---|---|---|---|---|
| typ (1.20 V, 25 °C) | **0.00 ns** | 0 | 0 | **MET (marginal)** |
| fast (1.32 V, −40 °C) | **−0.73 ns** | −20.0 ns | −0.068 ns | **VIOLATED** |
| slow (1.08 V, 125 °C) | **−20.2 ns** | −20,795 ns | 0 | **VIOLATED** |

Worst slow-corner path: a flop→flop combinational path (`_32757_`→`_31785_` in the
flattened netlist). Large max-slew violation counts at fast/slow (2.8 k / 5.6 k) point
at under-buffered high-fanout / long comb nets. The slow corner is far from closing.

## What this means (honest)
- **The chip meets 50 MHz only at the typical corner, and only marginally (WNS 0.00).**
  It does **not** close at the fast or slow corner as routed. The earlier
  "WNS 0.00, clean at 3 corners" was a *synthesis* estimate, not the routed STA, and a
  completed GDS job does **not** imply positive slack (LibreLane emits a GDS regardless;
  the WNS is a reported metric, not a gate).
- The pre-route **cell-delay** OpenSTA (`eval/gl`, slow −1.2 ns) was *optimistic* vs the
  routed slow (−20.2 ns), because it omits interconnect — so that earlier
  "cell-delay pessimism, routed is fine" explanation was backwards and is retracted.

## The fix — step 1 DONE: pipeline the PIFO head (implemented + verified)
The worst path was a long flop→flop chain through the appointment datapath: the PIFO
16:1 min-select tree (now over 32-bit keys) feeding — **combinationally, across the
module boundary** — the SoC's `tb - head_key` wrap-compare, the `fire` decode, and the
atomic 16-pin masked write. The PIFO's combinational `head_*` outputs put the whole
min-select tree *in series with* the SoC fire fabric in one clock.

**Change (rtl/pifo.ml): register the head snapshot.** The min-select tree + payload mux
now terminate at a pipeline register (`head_*_r`); the SoC fire path starts from that
flop. The slot being popped is masked out of the tree the **same** cycle (`eff_valid`),
so the registered head is never stale — no double-fire, no drop. Head is valid one cycle
after an insert; appointments are queued ahead of their fire-time, so this latency is
invisible to edge placement (the time base governs *when* an appointment fires, not the
pop latency).

Verification of the pipelined design (all re-run, all green):
- `formal/pifo_diff_tb.v` — 20,000-op differential vs an **independent, pipelined**
  spec reference (registered head + same-cycle `eff_valid` pop-mask): **PASS**.
- `formal/pifo_mutation.sh` — **5/5** mutants killed, incl. a new pipeline-specific
  mutant (popped slot NOT masked → stale-head double-fire): KILLED.
- All whole-chip testbenches (wrap / SETM / A3 / A11 / A13 / bridge / MT C9): PASS.
- `dune runtest`: exit 0 (full OCaml suite, incl. 3000-program RTL==emu fuzz).

**Measured effect (yosys + OpenSTA, cell-delay, typ 1.20 V/25 °C, 20 ns):**

| Scope | Worst reg→reg path, OLD (comb head) | Worst reg→reg path, NEW (registered head) |
|---|---|---|
| PIFO standalone | 11.32 ns (slack +8.49) | 10.18 ns (slack +9.70) |
| Full SoC | **13.42 ns (slack +6.46)** | **11.96 ns (slack +7.84)** |

The SoC worst path drops ~1.46 ns and the min-select tree is now isolated behind a flop
so PnR can buffer the PIFO and the fire fabric independently. This is cell-delay only
(no parasitics); it is a direction indicator, **not** a closure claim.

## Honest limits — step 2 if needed: documented PVT-safe clock
A ~1.5 ns cell-delay gain does **not** by itself erase a 20 ns *routed* slow-corner gap.
The routed slow violation was also driven by thousands of max-slew violations (under-
buffered high-fanout nets) and placement density, which the registered-head boundary
helps but does not guarantee to fix. The authoritative test is a **fresh routed STA** on
the pipelined netlist (next gds run). Until that confirms otherwise, the honest position
stands: **PE-Chip is a typ-corner 50 MHz part; for guaranteed-across-PVT operation it
must be clocked where the slow corner meets.** The TT clock is adjustable, so a lower
documented clock (with its routed slack) is a valid, stated fallback — never hidden.

## I/O paths
Excluded throughout — CMOS5L pads uncharacterised (organizer constraint). The
register-boundary edge accuracy (G6) and pad-delay envelope (E22/B5) cover the I/O side
separately; none of the above includes a pad model.
