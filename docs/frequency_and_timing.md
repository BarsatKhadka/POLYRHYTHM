# Clock, resolution, and frequency frontier (A12 / A15 / G8)

The datapath facts these three items reason about:

- Submission clock: **50 MHz** (20 ns period). The GDS STA closes clean at all three
  PVT corners (WNS ≥ 0; `src/config_merged.json`, `docs/metrics.md`).
- Timing resolution: **1 tick = 1 cycle = 20 ns** (one time-base increment).
- Appointment issue rate: **~1 per 2 cycles** (two-phase fetch) → an edge every
  40 ns per thread at best; 25 M appointments/s aggregate.
- Standalone sequencer closes ~96 MHz; the SoC critical path is the PIFO min-select
  tree, balanced to log2(16)=4 comparators specifically to hold 50 MHz.

## A12 — Clock target (decision: 50 MHz, documented)

The done-criterion is "post-route STA closes at all three corners with ≥15% margin,
**or the chosen lower clock is documented**." We take the second branch, with the
reasoning recorded:

- **50 MHz closes clean** at the three corners (WNS ≥ 0) in the hardened GDS. It
  divides the demonstrated protocol set cleanly: UART (any baud ≤ a few Mbaud), SPI
  (≤ ~12.5 MHz half-period at 2 ticks), I2C (100 k/400 k/1 M), WS2812 (1.25 µs bit =
  62 ticks), servo/DMX/CAN/IR — all have bit/half-bit periods ≫ 20 ns, so 20 ns
  resolution places their edges with < 1 % timing error.
- **100 MHz is the documented alternative** needed only by the two P1-stretch wire
  protocols: 10BASE-T has 50 ns Manchester half-bits = 2.5 ticks at 50 MHz (sub-tick,
  cannot place cleanly) but 5 ticks at 100 MHz. Moving to 100 MHz means re-closing
  the PIFO min-select tree (the known critical path) — feasible (the standalone
  sequencer already runs ~96 MHz; the tree would need one more pipeline stage or a
  narrower key compare). This is recorded as the clock the Ethernet track (C6) would
  re-target; the base submission ships 50 MHz because every non-stretch protocol
  meets spec there with margin.
- Quantifying the exact ≥15 % post-route slack is the G5/G6 refinement (back-annotated
  STA); the pass/fail (WNS ≥ 0 at 3 corners) is already established by the GDS run.

## A15 — Sub-cycle output timing (P2; reasoned deferral)

DDR / delay-tap output would push edge resolution below 20 ns. **Decision: not worth
the area/complexity for the demonstrated protocol set — deferred, with reason:**

- Every protocol in the breadth suites (41 across the families) has edge-placement
  tolerance ≫ 20 ns; none is limited by the 20 ns output grid (the pad-delay envelope
  G22/B5, not the tick, dominates real edge placement — and pads are uncharacterized
  by organizer constraint, so sub-tick output precision would be unobservable at the
  pin anyway).
- DDR output doubles the output-register toggle activity and needs a phase-aligned
  half-cycle clock or a delay line — both add area and a new timing-closure constraint
  on an already-dense 4×4 die (~50 % at single-thread, higher with threads).
- The cleaner lever for finer *effective* resolution is a higher clock (A12), which
  helps uniformly without a dual-edge datapath.
- Revisit only if a sub-20 ns-tolerance protocol is targeted (none in scope) — then
  DDR on the specific pin, measured in GL sim, would be justified. Until then the 20 ns
  tick is the documented output resolution.

## G8 — Frontier tests (exact limits + cause, linked to B10)

The expressiveness class (B10, `docs/expressiveness.md`) is bounded by two concrete
hardware limits — the **time-base resolution** (20 ns/tick) and the **issue rate**
(1 appointment / 2 cycles = 40 ns). Pushing the two stretch protocols to their edge:

| Protocol | Bit/half-bit | In ticks @50 MHz | Limiting factor | Verdict |
|---|---|---|---|---|
| Low-speed USB (1.5 Mbit/s) | 667 ns | ~33 ticks | fits; NRZI+bitstuff per bit within issue rate | **in reach** (C5 track) |
| **Full-speed USB (12 Mbit/s)** | 83 ns | **~4 ticks** | **issue rate**: NRZI + bit-stuff + CRC decision per bit needs > 1 appointment/bit, but only ~2 ticks of issue headroom per bit — the sequencer cannot compute-and-emit per 83 ns bit | **out of reach @50 MHz**; needs ≥100 MHz **and** a wider issue path (or a dedicated serializer). Cause: issue throughput, not the time base. |
| 10BASE-T (10 Mbit/s Manchester) | 50 ns half-bit | **2.5 ticks** | **resolution**: half-bit is sub-tick at 50 MHz | **needs 100 MHz** (A12) → 5 ticks/half-bit, then in reach (C6). Cause: time-base resolution. |
| Faster Ethernet (100BASE-TX, 125 Mbit/s) | 8 ns symbol | **0.4 ticks** | resolution **and** issue rate both exceeded by >10× | **out of reach**; would need a ~250 MHz+ clock and a hardware PCS/serializer — outside the reprogrammable-sequencer model (it becomes fixed-function). |

**Summary of the frontier:** the architecture comfortably covers everything up to
~low-single-Mbit/s line rates (bit period ≥ ~20 ticks). The hard ceiling is set first
by resolution (needs 100 MHz for 10BASE-T) and then by the per-bit issue throughput
(full-speed USB and above need either a much higher clock + wider issue, or a
fixed-function serializer that defeats the reprogrammability — the honest boundary of
"timing is data"). This is the quantitative statement of B10's limit.
