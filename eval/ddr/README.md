# Enabler (B): DDR output stage — 10 ns half-tick resolution at the 50 MHz clock

10BASE-T's Manchester half-bit is 50 ns. At the 50 MHz submission clock (1 tick =
20 ns) that is **2.5 ticks** — not integer, so a posedge-only output register
cannot place a half-bit edge. This is the resolution limitation the design doc
flagged as "needs 100 MHz".

A **DDR (dual-data-rate) output register** removes it without changing the 50 MHz
submission clock: one flop presents the pin level for the clock HIGH phase
(captured on the posedge), a second for the LOW phase (captured on the negedge),
and a phase mux selects live. The pin can then transition at the posedge
(t = k·20 ns) **or at the negedge** (t = k·20 ns + T_high). With a 50% duty clock
T_high = 10 ns, giving an **effective 10 ns output grid ⇒ 50 ns half-bit = exactly
5 half-ticks, at 50 MHz**. "An appointment firing on the half-cycle" = driving
`d_hi ≠ d_lo`, selected by one appointment half-phase bit.

Files: `ddr_out.v` (the stage), `ddr_duty_tb.v` (duty-cycle characterization).

## Area (yosys, sg13g2 typ)

`ddr_out` synthesises to **139.7 µm² per output pin** — 2× `sg13g2_dfrbpq_1`
(97.98 µm², the two phase flops) + 2× `and2` (reset gating) + `inv` + `mux2`.
Negligible against the 423,745 µm² zero-jitter chip (46% of the 6×4 tile) — one
such stage per Manchester line pin.

## Timing at BOTH clock edges (OpenSTA, 20 ns clock, waveform {0 10})

| corner                 | worst setup slack | worst hold slack |
|------------------------|-------------------|------------------|
| typ 1p20V 25C          | **+9.76 ns**      | +0.07 ns         |
| slow 1p08V 125C        | **+9.61 ns**      | +0.11 ns         |
| fast 1p32V m40C        | **+9.84 ns**      | +0.05 ns         |

Closes at both edges, all three corners. The negedge-capture flop has only the
clock **high half (10 ns)** to receive `d_lo`, and meets it with +9.61 ns slack
(slow) — because the stage itself is trivial logic. The real integration cost is
that the appointment engine must produce the negedge sub-sample `d_lo` within that
10 ns half-cycle; the main datapath already closes a full 20 ns cycle with
+6.76 ns slack, so the half-cycle sub-sample is the added constraint to design
against (flagged honestly, not yet integrated into the shipped SoC).

## Duty-cycle sensitivity (SDF-grade behavioural sweep, `ddr_duty_tb.v`)

The negedge-fired edge lands at the clock's **high time** T_high, not necessarily
10 ns. Measured half-tick vs duty cycle D:

| duty D | T_high | measured half-tick | error vs ideal 10 ns |
|--------|--------|--------------------|----------------------|
| 40%    | 8 ns   | 8.000 ns           | **−2.000 ns**        |
| 45%    | 9 ns   | 9.000 ns           | −1.000 ns            |
| 50%    | 10 ns  | 10.000 ns          | **0.000 ns**         |
| 55%    | 11 ns  | 11.000 ns          | +1.000 ns            |
| 60%    | 12 ns  | 12.000 ns          | +2.000 ns            |

**Tolerance, stated honestly:** half-tick error = (D − 0.5)·20 ns. Only
**negedge-fired** edges carry it; posedge-fired edges are exact. At a worst-case
40/60% duty the downstream RP2040 sees negedge-placed 10BASE-T edges displaced by
**±2 ns** (±4% of the 50 ns half-bit). This is within IEEE 802.3 clause-14 MAU
edge-jitter budgets, but it is a real sensitivity: the DDR path's half-ticks ride
on the source clock's duty cycle, so a duty-controlled / 50%-guaranteed clock is
required to hold the ±2 ns bound.

## Reproduce

```
source local-flow/env.sh
iverilog -g2012 -o /tmp/ddr_duty.vvp eval/ddr/ddr_duty_tb.v eval/ddr/ddr_out.v
for ps in 8000 9000 10000 11000 12000; do vvp /tmp/ddr_duty.vvp +THIGH_PS=$ps; done
```
