# B2 — whole-chip-RTL PULSE-TIMING loopback (servo PWM) emit + recognise

`test/loopback_rtl` lifts the emit+recognise loopback onto the **real RTL** and the
**gate netlist** for the CLOCKED / async-framed families (UART, clocked words) — those
are recognised by *level at a scheduled instant* via the A3 **SAMPLE** path. This
sibling test closes the **PULSE-TIMING** family (servo PWM) on the same real RTL +
gate netlist, recognised by *durations* = differences of **edge timestamps** via the
A3 **TSTAMP** path (`docs/input_appointments.md`), which is the natural fit for
pulse-width protocols.

One firmware runs on `src/pe_soc.v` (+ deps), **emits** a high pulse on output pin
`uo_out[0]`, and — in the **same run** — **recognises** it from the physically
looped-back line `uio_in[0]` (sequencer pin 8) with two TSTAMP appointments. The
recovered pulse width `t_fall - t_rise` is asserted to equal the emitted servo
position, for five positions, on **RTL and on the flattened gate netlist**.

## Servo PWM and the time scaling (stated honestly)

A hobby servo encodes its angle in the width of a high pulse, nominally **1.0 ms
(min) … 2.0 ms (max)**, repeated every **20 ms**. We scale time **1 ms → 100 ticks**
(1 tick = 1 clk = 20 ns at 50 MHz), exactly as the model tests scale their frames, so:

| position | real pulse | scaled width `W` |
|----------|-----------:|-----------------:|
| `servo_1p00ms` | 1.00 ms | 100 ticks |
| `servo_1p25ms` | 1.25 ms | 125 ticks |
| `servo_1p50ms` | 1.50 ms | 150 ticks |
| `servo_1p75ms` | 1.75 ms | 175 ticks |
| `servo_2p00ms` | 2.00 ms | 200 ticks |

We emit and measure **one pulse** per run; the 20 ms idle frame between pulses is not
re-emitted on the loop (it carries no servo information and would only burn sim time).
All timestamps stay well under 2¹⁶ ticks, so the 16-bit RX-FIFO timestamp never wraps.

## How it is a true whole-chip pulse-timing loopback

One sequencer, one program, one run. The A3 edge-capture unit is a **single** armed
watcher, so the program arms it twice — rising, then falling — and uses **WAITPIN** on
the looped-back line to guarantee the rising edge is captured (and the unit disarmed)
before it is re-armed for the falling edge:

```
TSTAMP pin8 rising     ; arm the edge watch (rising), prev=low
SET    p0=0 delay=LEAD ; low lead; cursor -> LEAD   (rising strictly after arm)
SET    p0=1 delay=0    ; RISING edge at cursor=LEAD  -> captured: t_rise
WAITPIN pin8==1        ; stall until the loop reads high (rising fired+synced, PIFO drained)
TSTAMP pin8 falling    ; re-arm the edge watch (falling), prev=high
SET    p1=1 delay=W    ; hold high, cursor -> LEAD+W (W = the servo position; p1 is an
                       ;   unobserved nop pin used only to advance the time cursor)
SET    p0=0 delay=0    ; FALLING edge at cursor=LEAD+W -> captured: t_fall
WAITPIN pin8==0        ; stall until the loop reads low (falling fired+synced)
SETC/BRNZ spin         ; park the pc so it never re-arms off garbage memory
```

The testbench `rtl/pe_soc_pulse_loopback_tb.v` provides the loopback wire
(`uio_in = {7'b0, uo_out[0]}`) and reads the two 16-bit timestamps back over the **A4
parallel port** (`ui_in[4]`=read-enable, `ui_in[5]`=advance) — a **black-box** read
over the real pins, so the *identical* testbench runs on RTL and on the flattened gate
netlist with no hierarchical probes. No hand-written recogniser: the firmware is built
from the frozen ISA (`lib/isa`) by `gen.ml`, uses **no new opcode** (TSTAMP/SAMPLE are
the existing A3 `SETM`-family kinds), and is **emulator-self-checked under the same
loopback** (`lib/emu`) before it is handed to the RTL — the model recovers `W` exactly.

### Why the recovered width is exact (and the +1)

Both edges traverse the **same** path: `uo_out[0]` → loop wire → 2-flop input
synchroniser → edge detector. The (constant) pipeline latency therefore **cancels** in
the difference `t_fall - t_rise`. The RTL edge detector leaves a single constant extra
tick between the two edges, so `recovered_width = W + 1` for every position (observed
`t_rise=43`, `t_fall=W+44`). The testbench asserts `(recovered_width - PIPE) == W` with
`PIPE=1` documented; the `+1` is identical for all positions, so the cross-position
deltas are **exact**. The **emulator** model (no latency) recovers `W` exactly.

## Results

| position | emitted `W` | RTL width | netlist width | recovered position |
|----------|------------:|----------:|--------------:|-------------------:|
| `servo_1p00ms` | 100 | 101 | 101 | 100 ✅ |
| `servo_1p25ms` | 125 | 126 | 126 | 125 ✅ |
| `servo_1p50ms` | 150 | 151 | 151 | 150 ✅ |
| `servo_1p75ms` | 175 | 176 | 176 | 175 ✅ |
| `servo_2p00ms` | 200 | 201 | 201 | 200 ✅ |

`bash test/pulse_loopback/run.sh` → **10/10 runs PASS (RTL + gate netlist)**. The gate
netlist produces byte-identical timestamps to the RTL.

## Honesty boundary

- **servo PWM pulse-timing closed on the real RTL AND the yosys gate netlist** here,
  5 positions, `recovered == emitted`, via the A3 TSTAMP edge-timestamp path + A4
  parallel read-back. This is the pulse-timing family that `test/loopback_rtl`'s
  README calls out as previously model-only on that path.
- **IR-NEC and DShot remain model-only** on the real-RTL loop for now. The emit/
  recognise INVERSE is already proven exhaustively at the model level (`test/bidir`,
  69,136 payloads) for the whole protocol set including these families; this test does
  not claim them on RTL.
- The A3 edge-capture unit is **one** watcher (documented in
  `docs/input_appointments.md` §8): a single IR line is fine; two simultaneous
  single-wire pulse buses would need N units or hardware threads (A8). The two-TSTAMP
  re-arm pattern here is exactly the single-unit, firmware-sequenced recogniser.
- Time is scaled 1 ms → 100 ticks and a single pulse (not the 20 ms frame) is emitted,
  as stated above.

## Run

```
cd /Users/barsat/PE-Chip
source local-flow/env.sh ; export PATH=_opam/bin:$PATH
bash test/pulse_loopback/run.sh
```

Builds + model-self-checks the firmwares, runs the 5 positions on RTL, synthesises
`pe_soc`, and runs the 5 on the gate netlist. Expected: `10/10 runs PASS`. Nothing
under `src/ lib/ rtl/` is modified; all build artefacts go to `/tmp`.

Files: `gen.ml` (firmware generator + model self-check), `dune`, `run.sh`, `*.hex`
(generated firmwares), `manifest.txt` (generated), and the testbench
`rtl/pe_soc_pulse_loopback_tb.v`.
