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

## The fix (architecture, not spin)
Two honest paths, either closes it:
1. **Pipeline the critical path.** The worst path is combinational flop→flop through
   the appointment datapath (the PIFO min-select tree feeding the fire/masked-write, now
   over the widened 34-bit payload). Registering the min-select result (one extra
   pipeline stage, absorbed by the time base, which is what governs edge timing — not
   the fetch/pop latency) and/or splitting the fire path should cut the slow-corner path
   substantially. This is tracked as the concrete next RTL change.
2. **Spec a lower clock.** If closure work is deferred, the chip must be clocked where
   the slow corner meets — the slow WNS says the slow-corner path is well over 20 ns, so
   a guaranteed-across-PVT clock is materially below 50 MHz. The TT clock is adjustable,
   so this is a valid fallback, but it must be stated, with its routed slack, not hidden.

## I/O paths
Excluded throughout — CMOS5L pads uncharacterised (organizer constraint). The
register-boundary edge accuracy (G6) and pad-delay envelope (E22/B5) cover the I/O side
separately; none of the above includes a pad model.
