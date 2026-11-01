# B5 — Firmware-calibrated pad skew (design note)

Status: DESIGN landed; RTL + GL experiment deferred to the ISA-v2 / gate-level batch.
Depends on: A1 wrap-safe time (`docs/wrap_safe_time.md`), A2 atomic multi-pin
(`docs/atomic_multipin.md`), the §2 due-or-overdue fire rule + `late` flag
(`docs/execution_spec.md`), the host port config space (`docs/host-port.md`).
Done-when experiment: `test/padskew` (gate-level, described in §8).

## 1. Problem

The organizer provides **no pad characterization and no silicon back** (ROADMAP
"two organizer facts"). So after fabrication every I/O pin has an **unknown,
fixed per-pin delay** — pad RC, package bond-wire length, board trace length,
level-shifter / Pmod propagation — that we cannot measure before tape-out and
cannot trim in silicon. Two edges the architecture scheduled for the *same* tick
can emerge from two pins several hundred picoseconds to nanoseconds apart. For a
protocol where clock and data must settle together (SPI SCLK/MOSI, a parallel
bus strobe, a differential pair), that per-pin spread is a timing violation, not
jitter — exactly the hazard A2 removes *inside the chip* but which the pads
re-introduce *outside* it.

**The lever: timing is data.** A fire-time is a number the firmware computes. If
a pin is physically late by δ, schedule its edge δ *earlier*. A per-pin
delay-offset table, applied when an appointment is pushed, corrects board/pad
skew purely in firmware, with no RTL change per board and no silicon trim:

```
effective_fire_time = fire_time + skew_offset[pin]
```

This is the one correction a conventional fixed-function peripheral cannot make —
its timing is baked into gates, not held in a loadable number.

## 2. Where the offset table lives

A small **register file: 16 signed entries, one per nameable pin** (the `pin`
field is 4 bits → 16 pins; `docs/architecture.md` §4). It lives in the host-port
**config space** (`docs/host-port.md` address map, `0x204+`), as a dedicated
block:

| address | contents |
|---|---|
| `0x210 + i`  (i = 0..15) | `skew_offset[i]`, signed, one per pin |

* **Loadable over the host port**, like every other config register (write cmd
  `0x01` to the address, R/W). It is written during boot (host-port boot
  sequence step 3, "host writes config") and may be re-written between runs. It
  is **not** in the ISA: skew is a board/deployment property, not program logic,
  so it belongs with pin modes and shift direction, not in an opcode. (The
  `docs/host-port.md` open question 4 "config here or in the ISA" resolves to
  *here* for skew.)
* It is **not** program SRAM, so it survives a `run=0`/`run=1` cycle and does
  not cost instruction words; it is cleared only by `reset`.
* Reset value `0` for every pin → the uncalibrated chip behaves exactly as today
  (`effective = fire_time + 0`). Calibration is purely additive opt-in.

## 3. Bit width and range

* **Per-entry width: signed 8-bit (two's complement), range −128..+127 ticks.**
  At 50 MHz (20 ns/tick) that is ±2.56 µs of correction — orders of magnitude
  more than any physical pad/board skew, which is sub-tick to a few ticks. The
  generous range costs 16 × 8 = **128 flip-flops ≈ 6,272 µm² (~1.1%)** at the
  measured 49 µm²/flop, comparable to the existing config register file; the
  width is chosen for headroom, not need.
* **Granularity is one tick.** B5 corrects skew to **integer time-base ticks**
  (20 ns). Real pad skew has a sub-tick residual; aligning edges *finer* than one
  clock is out of scope for B5 and is exactly what A15 (sub-cycle DDR / delay-tap
  output) would buy. So the honest claim, and the done-when bar (§8), is
  **"re-aligned to within one clock,"** not "to zero."
* Offsets are applied as a **signed add modulo 2^W** against the time base (W =
  the adopted timestamp width; 16 today, **32 after A1**), so the correction
  composes with wrap-safe arithmetic — see §6.

## 4. How and when it is applied — at push, not at fire

The offset is added **once, at enqueue**, as the key is written into the PIFO —
not at fire time. In `src/pe_soc.v` the key assignment today is:

```verilog
// src/pe_soc.v:83  (today)
wire [15:0] ins_key = seq_now;
```

B5 replaces it with a single signed add indexed by the appointment's pin:

```verilog
// B5: correct for per-pin pad skew as the appointment is pushed
wire signed [7:0] skew = skew_offset[q_pin];              // 16-entry reg file, host-loaded
wire [W-1:0]      ins_key = seq_now + {{(W-8){skew[7]}}, skew};  // sign-extended add, mod 2^W
```

**Why at push.** The PIFO is a priority queue keyed on the fire-time
(`rtl/pifo.ml`, `ins_key` → `head_key`). If the skew-corrected key is what gets
inserted, the queue **stays time-ordered on *effective* times** and the existing
pop/min-select/compare network is unchanged — B5 touches only the value written
to `ins_key`, exactly as A1 touches only the compare and A2 touches only the
payload. Applying it at fire time instead would require re-sorting the head after
correction, which the single-pop-per-cycle PIFO cannot do; push-time correction
is free.

### Ordering implication (the subtle part)

The sequencer still emits appointments in program order with relative `delta_t`
semantics (`docs/architecture.md` §5, "Δt is relative to the previous edge").
Those nominal keys are monotonic. Adding a **different** signed offset per pin can
re-order two appointments on *different* pins whose nominal keys are close: if
appointment X (pin a, nominal key `kx`) and Y (pin b, nominal key `ky > kx`) have
`kx + skew[a] > ky + skew[b]`, then Y now has the smaller effective key and the
PIFO fires Y first. **This is correct and intended** — the whole point is that
Y's pin is physically slower, so Y must launch earlier to *arrive* aligned with
X. The queue re-sorting on effective keys is the mechanism that delivers the
alignment.

Two consequences to state honestly:

1. **Same-pin ordering is never disturbed.** Two appointments on the same pin get
   the *same* offset, so their relative order and spacing are preserved exactly —
   skew is a rigid translation of each pin's whole timeline, not a per-edge warp.
   The `delta_t` between two edges on one pin is unchanged.
2. **A negative offset can make an effective key land at or behind `tb`** (the
   appointment is now "due or overdue" the moment it is pushed). This is not a new
   failure mode: it is precisely the case the **§2 due-or-overdue rule
   (`fire = tb >= head_key`, `src/pe_soc.v:90`) plus the sticky `late` flag**
   already handle — the appointment fires as soon as possible and lateness is
   observable. The certifier (§6) keeps offsets small enough that this is the
   intended "fire now" case, not a dropped deadline.

## 5. Interaction with multi-pin appointments (A2)

A2 fires a **masked set of pins in one clocked assignment**
(`pins <= (pins & ~mask) | (values & mask)`, `docs/atomic_multipin.md` §4) — by
construction every pin in the mask moves on the **same `tb` tick**. B5 wants to
move different pins by *different* offsets. These two goals are in direct tension
and the resolution must be explicit:

* **An A2 masked appointment carries a single group offset**, not 16 independent
  ones. The push-time add uses one representative offset for the whole mask
  (recommended: the offset of the mask's **lowest-indexed pin**, or an explicit
  `skew_group` field; the choice is documented, not silent). The group still
  fires atomically on one tick — A2's guarantee is preserved — but it is aligned
  only to that group offset.
* **Residual intra-group skew is the spread of the per-pin skews within the
  mask.** B5 cannot flatten it without giving up A2's single-cycle write. So the
  rule is a genuine trade-off, stated plainly:
  * If the pins in a simultaneous group have skews within one tick of each other
    (the common case for same-bank pads), the group offset aligns all of them to
    within one clock — A2 and B5 coexist with no loss.
  * If a group's pins have skews differing by **more** than one tick and that
    matters, the firmware must choose: keep A2 atomicity (accept the residual
    spread, flagged), or split the group into per-pin single appointments (lose
    A2's one-cycle atomicity, gain full per-pin alignment), or reach for A15
    sub-tick taps. The compiler picks per protocol; the certifier reports the
    residual.

This is the honest statement of the B5×A2 boundary, and it is the only place the
two novelty-stack items interact.

## 6. Interaction with wrap-safe time (A1)

The skew add happens **before** the key enters the queue, and the key is then
compared with A1's **serial-number (RFC-1982) arithmetic**
(`docs/wrap_safe_time.md`): `fire = ~((tb − head_key)[W−1])`. A signed add of a
small offset to a key is well-defined mod 2^W and composes with the
signed-difference compare for free — the wrap is what makes *both* rules correct.
Two obligations fall out:

* **Width.** `skew_offset` is sign-extended to W bits before the add; when A1
  widens `tb`/keys/`seq_now` from 16 to 32 bits, the add widens with them. No
  other change.
* **Certifier (`test/schedcert`).** A1 already requires every live key to sit
  within the horizon `H = 2^(W−1)` ticks of `tb`. B5 adds the obligation that the
  certifier check the horizon **on the corrected key**, and that it bound the
  table: `|skew_offset[pin]| ≤ SKEW_MAX` with `SKEW_MAX` folded into the horizon
  margin, so a corrected key can never be pushed outside the half-range window
  (which would mis-order under serial-number compare). With the 8-bit range and a
  32-bit horizon this is trivially satisfied; the check makes it sound rather than
  assumed.

## 7. How the offsets are measured — the calibration routine

Two routines, both producing a per-pin integer-tick offset the host writes into
the table of §2. Both set `offset[pin] = −round(measured_delay[pin] / t_clk)`
(negative, to launch a slow pin earlier), then **iterate** until the residual is
< 1 tick.

**(a) Loopback self-calibration (no instruments).** Reuses the B6 BIST loopback
(`docs/bist.md`): drive a step edge on pin *i*, and capture the tick at which it
is observed back through the input path, relative to a chosen **reference pin**
driven on the same scheduled tick. The difference in observed arrival ticks is
`measured_delay[i] − measured_delay[ref]`. This measures **relative** skew (every
pin aligned to the reference), which is exactly what matters for coordinated
multi-pin edges; the absolute pad delay is unobservable without an external clock
and does not need correcting. The routine walks all 16 pins against the
reference, computes offsets, writes them, and re-runs to confirm residual < 1
tick. This runs **at boot, on the chip itself**, through the internal-loopback
mux B6 already provides.

**(b) External-reference calibration (bench / board).** A scope or logic analyzer
(or the TT demo board's RP2040 timing-capture) measures each pin's edge time
against a reference pin on a known pattern; the host computes offsets and writes
them over SPI. This also captures **pad + Pmod** delay that internal loopback
cannot see, so it is the more thorough one-time board characterization; routine
(a) then tracks any drift. Both write the same table, so firmware is identical.

## 8. Done when — the gate-level experiment (`test/padskew`)

> **A gate-level sim with injected per-pin delays shows edges re-aligned to within
> one clock after calibration.**

Exact procedure, wired into CI as `test/padskew`:

1. **Model.** Take the routed/synth netlist (the same one E21 SDF-sims). On each
   output pin (`uo_out`, `uio_out`) insert a **per-pin transport delay** `d[pin]`
   — a distinct injected value, e.g. `d = {0, 3, 7, 1, 5, ...}` ticks (or an SDF
   IOPATH delay), representing the uncharacterized pad/board skew. These `d[pin]`
   are the sim's ground truth and are **hidden from the firmware**.
2. **Stimulus.** Run a firmware that schedules a **coordinated multi-pin edge**
   where alignment is the spec — e.g. an SPI SCLK launch with MOSI (A2 masked
   appointment), or a parallel-bus strobe with its data bits — all nominally on
   the same tick.
3. **Uncalibrated baseline.** With `skew_offset = 0`, observe the edge times at
   the delayed pin-model outputs. **Assert the max pairwise misalignment > 1
   clock** (the bug exists), recording the spread = max(d) − min(d).
4. **Calibrate.** Run the §7 routine (loopback form in sim, or feed the known
   `d[pin]` directly as the "measured" vector), compute
   `offset[pin] = −round(d[pin]/t_clk)` relative to the reference pin, and write
   the table over the host SPI port — exactly the real boot path.
5. **Calibrated re-run.** Re-run the **identical firmware** (nothing in the
   program changed — the correction is pure data). Observe the edge times again.
   **Assert the max pairwise misalignment ≤ 1 clock** across every coordinated
   group, and that no deadline was dropped (the `late` flag reflects only
   intended negative-offset "fire-now" cases, and the recovered protocol
   transaction is correct).
6. **Pass/fail.** The test passes iff step 3 shows misalignment and step 5 shows
   alignment ≤ 1 clock — i.e. calibration measurably closed the skew. This is the
   per-protocol row of the E22 pad-delay envelope ("before and after
   calibration").

Negative control: a pin with `d[pin]` deliberately larger than `SKEW_MAX·t_clk`
must either stay flagged (cannot be corrected within range) or widen the table —
confirming the experiment can distinguish "corrected" from "out of range" rather
than always passing.
