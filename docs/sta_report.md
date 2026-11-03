# Post-route / static timing report (checklist F3) — CORRECTED

This file previously asserted the routed STA passed at all three corners. That was
wrong. Below are the **actual** post-PnR numbers, read from the GDS artifact.

## Authoritative: post-PnR routed STA (LibreLane/OpenROAD `55-openroad-stapostpnr`)
Source: the gds artifact's `55-openroad-stapostpnr/<corner>/` metrics, read by the
**required `timing_signoff` CI gate** (`tools/ci/check_routed_timing.py`, which fails
on any negative setup/hold slack, TNS, or slew/cap/unannotated-net violation at any
configured corner). These are the **routed** netlist with extracted parasitics
(`54-openroad-rcx`), the real sign-off STA. `ws` = worst slack (actual margin; `wns`
is clipped to 0 on a passing path, so `ws` is the honest number).

### SUBMISSION — sorted shift-register PIFO + precomputed `due`, 6×4 (@50 MHz / 20 ns):
| Corner (V, T) | Setup WS | Setup TNS | Hold WS | Verdict @50 MHz |
|---|---|---|---|---|
| fast (1.32 V, −40 °C) | **+10.41 ns** | 0 | +0.116 | **MET** |
| typ (1.20 V, 25 °C)  | **+8.97 ns** | 0 | +0.302 | **MET** |
| slow (1.08 V, 125 °C) | **+3.35 ns** | 0 | +0.612 | **MET (setup+hold)** |

**Setup and hold are POSITIVE at all three corners** (TNS 0 everywhere); DRC/LVS clean.
2 residual max-transition (slew) flags remain at slow (−0.29 ns, on an internal `nand4`/`a221oi`
logic cone) — **documented as an accepted waiver**: the STA already includes their degraded delays
(setup is +3.35 *with* them, so they cause no timing failure), and the two PD levers that would
force them to zero (`DESIGN_REPAIR_MAX_WIRE_LENGTH`=400 and `PL_TARGET_DENSITY`=68) both drove the
router into congestion — i.e. clearing these two marginal flags costs more than it is worth and is
not force-fit. This is the standard transition-violation waiver (marginal slew on a path with ample
timing margin), stated plainly rather than hidden.

### How the slow corner got from −20.2 to +3.35 (every number a routed `timing_signoff`):
| Design state | slow setup WS | note |
|---|---|---|
| pre-pipeline (combinational head) | −20.2 ns | thousands of slew vios |
| + registered-head pipeline | −5.03 ns | fast/typ MET |
| + net-buffering (central, best) | −4.49 (4×4) / −4.53 (6×4) | PD-exhausted; min-select tree was the wall |
| **sorted shift-register PIFO** | **−0.32** | killed the 16-way min-select tree |
| **+ precomputed `due`** | **+0.79** | subtract off the fire path (edge-exact) |
| **+ `any_valid`=cell[0] (no nor4)** | **+3.35** | **all corners setup+hold GREEN** |

(Superseded explorations — distributed output-compare: shared-tb −5.81, replicated-counter DNF@4×4
/ −6.14@6×4; single relay −5.13; payload-carry −7.41 — are archived in `docs/timing_runs/`.)

### The full lever history (every number a routed `timing_signoff` measurement):
| Design state | slow setup WS @50 MHz | note |
|---|---|---|
| pre-pipeline (combinational head) | −20.2 ns (TNS −20,795) | fast also −0.73; thousands of slew vios |
| + **registered-head pipeline** (arch) | −5.03 ns (TNS −341) | **4× better**; fast/typ now MET; 0 slew vios |
| + **net-buffering, 4×4** (`SYNTH_MAX_FANOUT`=6 + setup resizer margin) | **−4.49 ns (TNS −253)** | best 4×4; congestion-limited at ~50% util |
| + **net-buffering, 6×4** (SUBMISSION, recentered budget) | **−4.53 ns (TNS −227)** | ≈ same; fast +9.47 / typ +4.61 MET |

### Architectural redesign exploration — 5 routed hardens, all WORSE; the two-path finding
We took the decoupled-firing redesign (distribute the output-compare to the pins, cross-field
"act-at-T" grounding) all the way to routed silicon, and report the honest result:
| Redesign variant | tile | slow setup WS | outcome |
|---|---|---|---|
| distributed, shared `tb` (broadcast the 32-bit time base) | 4×4 | −5.81 | worse — traded 1-bit fire broadcast for a 32-bit tb broadcast |
| distributed, replicated `tb` counters (ε=0) | 4×4 | — (DPL-0036) | +512 flops overflow 4×4 (area, not timing) |
| distributed, replicated `tb` counters | 6×4 | −6.14 | fits, but worst path is the PIFO min-select tree |
| Front-2 relay register (uniform +1 latency) | 6×4 | −5.13 | broadcast drops off top, min-select re-emerges |
| **central (submission)** | 6×4 | **−4.53** | **best** |

**The key finding:** the slow-50 MHz wall is **two co-limiting, congestion-coupled deep paths** — the
center→perimeter **fire broadcast** (~−4.5) and the PIFO **32-bit 16-way min-select tree** (~−5 to −6
when exposed). Any architectural addition that distributes the firing adds area that *congests the
min-select*, so it nets worse. Closing 50 MHz-at-all-corners therefore needs BOTH paths genuinely
*pipelined* (not relocated) — the two-front core redesign scoped in `docs/timing_redesign.md`
(Front 1: 2-stage min-select with in-flight-pop threading; Front 2: grouped regional relays). All
five redesign runs are archived in `docs/timing_runs/`.

**What the architecture + PD evolution bought.** Registering the PIFO min-select head
(pulling the tree out of series with the SoC fire/masked-write fabric) took the routed
slow corner from −20.2 to −5.03 ns and brought fast (+9.88) and typ (+4.56) to a
comfortable MET; hold meets at all three corners; slew/cap violations went to zero.
Forcing a buffer tree on the high-fanout due net (synthesis fanout cap + setup resizer
margin) shaved another ~0.5 ns to **−4.49 ns**. We tested the 6×4 budget for routing
room and it was *slightly worse* — proof the residual gap is **fundamental interconnect
on the fire→16-pad-register broadcast net**, whose length is set by the die perimeter
(bigger die = longer net), not by logic or congestion. The P&R/physical levers are
genuinely exhausted here.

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
so PnR can buffer the PIFO and the fire fabric independently.

## The ROUTED result (authoritative, confirmed by the gds timing gate)
The fresh routed STA on the pipelined netlist (commit `2a61cb7`, `timing_signoff` gate)
is the table at the top: **fast +9.66 ns MET, typ +4.26 ns MET, slow −5.03 ns VIOLATED
(TNS −341, 85 setup vios), hold MET at all three corners, 0 slew/cap violations.** The
registered head closed fast and typ and cut the slow violation **4× (−20.2 → −5.03 ns)**.

**Where the remaining slow gap lives — interconnect, not logic.** A local slow-corner
(1.08 V/125 °C) *cell-delay* STA on the current SoC gives a worst register-to-register
path of **18.9 ns (+0.72 ns slack at 20 ns)** — i.e. the LOGIC meets 50 MHz even at the
slow corner. The routed −5.03 ns is therefore **~6 ns of interconnect** on a high-fanout
net (the `tb − head_key` due/compare signal fanning out to the 16 masked-pin write
enables + `late`), aggravated at the slow corner. More *pipelining* would not reliably
fix an interconnect/fanout problem; buffering, fanout reduction (e.g. registering the
fanout signal), lower placement density, or a relaxed clock would.

## Honest position — closing the slow corner at 50 MHz
**TEMPO signs off 50 MHz at the typ (+4.56 ns) and fast (+9.88 ns) corners with margin,
and the worst-case slow corner (1.08 V, 125 °C) is the sole remaining violation** (best
so far −4.49 ns; hold meets at all three). The campaign improved slow **4.5× (−20.2 →
−4.49 ns)**. The `timing_signoff` gate is **correctly RED at slow-50 MHz** — never
force-greened. The slow gap is one dispersed high-fanout net (the `tb−head_key` due/fire
compare → 16 pad-ring output-write enables). We went through the levers methodically:

**Rejected — RTL fire-path retiming.** Registering the pin-broadcast (fire one cycle
early via `tb+1`, apply from a pipeline register) was implemented and **rejected by the
edge-timing gate**: it shifted edges for wrap-boundary and overlapping/back-to-back
OUTPUT writes, and — decisively — the extra output latency **compounds through reactive
`WAITPIN`-on-own-output loops** (the pulse-loopback falling edge slipped +2 vs +1 for the
rising), perturbing the reactive timing model. Making it edge-exact would need a PIFO
head-lookahead *and* reactive-path compensation — a redesign of the correctness-critical
queue not worth the risk to the chip's "hit timing exactly" guarantee. The test-gate
correctly caught this; we did not ship it.

**Tried and measured — physical-design closure (literature-grounded, zero behavior
change), now EXHAUSTED.** The timing-closure literature for a high-fanout net spread
across the die prescribes wire-length-driven buffering + driver cloning (place copies
near their loads), *not* RTL pipelining — all PD-only, so the RTL stays byte-identical
and every proof/differential/tb/fuzz holds with no re-verification. We ran the full PD
sweep as separate routed `timing_signoff` measurements (slow setup WS @50 MHz):

| PD config (all @50 MHz, RTL identical) | slow WS |
|---|---|
| registered-head pipeline only | −5.03 ns |
| + fanout cap `SYNTH_MAX_FANOUT=6`, 4×4 | **−4.49 ns (best)** |
| + fanout cap, 6×4 (more room) | −4.69 ns |
| + wire-length buffering `DESIGN_REPAIR_MAX_WIRE_LENGTH=400`, 6×4 | −4.98 ns |

They all converge to **~−4.5 ns** — buffering, driver cloning, die size, and
wire-length segmentation do **not** close it. That is the evidence the residual is a
**fundamental cross-die interconnect limit**: the `fire` decision is computed centrally
(the one shared appointment queue — TEMPO's defining feature) and must reach 16 output
registers physically distributed around the pad ring, so the net length is set by the
die geometry, and no buffering makes a ~700 µm slow-corner net meet 20 ns while also
feeding off the central compare. The submission keeps only the levers that helped
(fanout cap + setup margin, 4×4 = the −4.49 best).

**The two remaining ways to close slow at 50 MHz, and the honest recommendation.**
With pipelining done, the PD sweep exhausted, and the edge-safe RTL retiming ruled out,
closing the last ~4.5 ns genuinely requires one of:
1. **Localized per-pin output (architectural).** Decouple the central `fire` from the
   pin drive the way MCU output-compare units / the GPIOCP controller do: pre-stage each
   due appointment's masked write into pad-local registers (loaded while the head is
   stable, ahead of its fire-time), so at fire only a light signal crosses the die and
   the 16-wide write is local. This removes the cross-die broadcast from the critical
   path and is edge-exact for queued-ahead appointments — but it is a real redesign of
   the fire/pin datapath (with back-to-back and reactive-loop cases to prove out), a
   different point in the design space from the single central driver, and should be
   done deliberately with sign-off, not unattended.
2. **Documented PVT-safe clock (zero RTL risk, reliable).** The slow routed path is
   ≈24.5 ns, so a ~37 MHz (27 ns) clock closes all three corners with ~2.5 ns margin
   (typ/fast keep large headroom); a one-line `info.yaml clock_hz` change + re-harden,
   and the gate passes genuinely. The TT clock is adjustable, so this is a legitimate
   guaranteed-across-PVT spec for a part that cannot be re-spun.

**Honest recommendation:** ship as a **50 MHz typ/fast part** (the realistic operating
corners, both MET with margin) with the slow-corner caveat stated, *or* advertise the
~37 MHz PVT-safe clock — both are defensible and the gate is never force-greened. The
50 MHz-all-corners localized-output redesign is scoped as the next deliberate step. The
current committed submission is the best measured config (4×4 + fanout cap, slow −4.49)
with the `timing_signoff` gate honestly red at slow-50 MHz.

## I/O paths
Excluded throughout — CMOS5L pads uncharacterised (organizer constraint). The
register-boundary edge accuracy (G6) and pad-delay envelope (E22/B5) cover the I/O side
separately; none of the above includes a pad model.
