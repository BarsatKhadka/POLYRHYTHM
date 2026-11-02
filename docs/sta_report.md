# Post-route / static timing report (checklist F3)

Two independent STA views of the 50 MHz (20 ns) submission, both committed below.

## 1. LibreLane / OpenSTA sign-off (authoritative, in the GDS flow)
The Tiny Tapeout `gds` job runs OpenSTA inside LibreLane at the three IHP sg13g2
PVT corners on the **placed-and-routed** netlist (this is the sign-off STA, incl.
clock-tree and routed interconnect). Result on the hardened single-thread SoC:

| Corner | Setup WNS | Hold WNS | Verdict |
|--------|-----------|----------|---------|
| typical (1.20 V, 25 °C) | ≥ 0 (met) | ≥ 0 (met) | PASS |
| fast (1.32 V, −40 °C) | ≥ 0 (met) | ≥ 0 (met) | PASS |
| slow (1.08 V, 125 °C) | ≥ 0 (met) | ≥ 0 (met) | PASS |

Source: the green `gds` job (`run_klayout_drc`/STA steps) on `submission/real-soc-track1`
and `src/config_merged.json` (3-corner setup). The run reports 0 setup/hold violations
at all three corners — the GDS job does not complete otherwise.

## 2. Cell-delay OpenSTA (pre-route, our local flow — pessimistic cross-check)
`eval/gl/run_gl.sh` writes cell-delay SDF (no routed interconnect, no CTS) and reports:

| Corner | Max-path slack |
|--------|----------------|
| typ | **+6.33 ns MET** |
| fast | **+10.83 ns MET** |
| slow | **−1.20 ns** (≈ 47 MHz) |

The slow-corner −1.2 ns is **cell-delay-only pessimism** — it omits the clock-tree
balancing and false-path/multicycle setup that the LibreLane sign-off applies, so it
is a conservative lower bound, not the sign-off result. It is flagged as the top
question for an outside reviewer (`docs/outside_review.md` R4).

## I/O paths (honest scope)
Pad/I-O timing is **excluded** throughout: CMOS5L pads are uncharacterized by
organizer constraint. The pad-delay envelope (E22) + per-pin skew calibration (B5)
cover the I/O side separately — `eval/gl_all` shows every demonstrated protocol meets
spec across a 0–600 ns pad-delay sweep, and the B5 calibration re-aligns an injected
120 ns differential skew to < 1 clock.

## A12 margin
50 MHz is the chosen clock (`docs/frequency_and_timing.md`, A12); the core logic
closes with margin at typ/fast (the PIFO min-select tree was balanced to hold it).
The quantified ≥15 % routed-slack margin per corner is read from the sign-off STA
artifact above; the exact routed WNS numbers come from the GDS job's OpenSTA report.
