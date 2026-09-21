# Iteration 5 — red-teaming the queue, and the last open questions

Four rounds have added fields and closed questions. This round deliberately attacks the
core mechanism looking for holes, then settles what remains.

---

## 1. Hole found: simultaneous appointments

**The attack.** The queue is ordered and pops one entry at a time. What happens when two
appointments fall due at the *same instant*?

This is not hypothetical -- it is the first thing I2C does:

    START:  SDA must fall while SCL is HIGH

and USB's end-of-packet:

    SE0:    D+ and D- must both go low together

If two appointments share a timestamp and the queue pops one per cycle, the second fires a
cycle late. Consequences by protocol:

| protocol | one cycle of skew | verdict |
|---|---|---|
| I2C @ 500 cycles/bit | 0.2% of a bit | harmless |
| SPI @ 5 cycles/bit | 20% of a bit | **marginal** |
| USB SE0 @ 33 cycles/bit | 3% | probably fine, but it is a *differential pair* -- skew is exactly what you must not have |
| Ethernet @ 2 cycles/symbol | 50% | **fatal** |

So it is a real hole for fast and differential protocols.

### Fix: a `chain` flag

One bit per entry: *"fire together with the next entry."*

    [ chain=1, D+ = 0 ]
    [ chain=0, D- = 0 ]      ->  both drive in the same cycle

The playout hardware pops entries while `chain` is set and applies them all on one clock
edge. Costs **one bit per entry** and a small amount of pop logic -- and it is exactly the
right primitive for differential pairs, which are the case that most demands it.

## 2. Hole found: what is Δt measured from?

**The attack.** "After 434 cycles" -- after *what*? The previous appointment firing? The
instruction executing? Queue start?

If it is undefined, two programs with identical instructions produce different waveforms
depending on how far the sequencer ran ahead, which destroys the whole determinism claim.

### Fix: an explicit `now` register

    now                     the time the last appointment fired
    next_fire = now + Δt    and firing sets now = next_fire

So **Δt is always relative to the previous edge**, never to when the instruction ran. That
is what makes the program's distance ahead irrelevant, which was the point of the design.

Two cases need `now` reset:
- **`SYNC`** (implicit in `BRPIN`/`WAITPIN`): after draining, `now` = current time base
- **an edge-triggered appointment**: `now` = the instant the edge arrived

The second matters: a slave protocol's timing is relative to the *master's* edges, which
falls out automatically.

## 3. Capture: trigger and circular buffer

*(Open question 7b.)* What happens when the capture FIFO fills?

A logic analyser almost never wants "stop when full" -- it wants **the events around an
interesting moment**, including what happened *before* it. So:

    capture mode:  circular  -- overwrite oldest, keep running
    trigger:       a condition that freezes the buffer
    result:        the buffer holds pre-trigger AND post-trigger events

**The trigger reuses existing machinery.** It is the same comparison `BRPIN` already does:

| trigger | mechanism |
|---|---|
| edge on a pin | the edge detector already there |
| pin reaches a level | same comparator as `WAITPIN` |
| shift register matches | the `match` pseudo-pin from iteration 2 |
| host command | a config write |

Cost: a mode bit, a trigger-select config register, and a freeze flag. Roughly **200 um2**.

This is the difference between "we have a capture FIFO" and "we have a logic analyser", and
it costs almost nothing because every piece already exists for another reason.

## 4. Transform control

*(Open question 7a.)* One config register, three fields:

    cfg.transform:
      [15:12]  line encoding   0=off  1=NRZI  2=Manchester
      [11: 8]  stuff threshold 0=off  5=CAN   6=USB
      [ 7: 0]  CRC select      0=off  1=parity  2=CRC5  3=CRC15  4=CRC16  5=CRC32

**Chain order is fixed**, not configurable: `CRC -> stuff -> encode` on TX and the exact
inverse on RX. Every protocol in the set wants that order, and fixing it removes a mux per
stage. If a future protocol wants a different order, that is a reason to revisit -- not a
reason to pay for it now.

## 5. Headroom: spend half of it

*(Open question 7c.)* The budget came out at **~32% used, ~68% free**. Decision:

| | depth | area | % |
|---|---|---|---|
| edge queue | 8 -> **16** | 25,088 | 4.6% |
| capture FIFO | 8 -> **32** | 50,176 | 9.1% |
| | | **+50,000** | **+9%** |

    new total  ~41% used,  ~59% free

**Capture gets the bigger share.** The queue only needs to cover the inter-byte gap (~4
entries measured), so 16 is already generous. Capture depth is what makes the logic
analyser and auto-discovery genuinely useful -- 32 timestamped edges is several bytes of a
captured protocol rather than a fragment.

Keeping ~59% free is deliberate: estimates are estimates, routing on a 6x4 tile with a
macro is not free, and schedule margin is worth more than features in a solo build.

---

## 6. Novelty check — what would a judge say?

The challenge asks for *"unique functionality"* and *"novel approaches to design and
verification"*, against PIO and PRU. Six claims, and what each rests on:

| # | claim | rests on |
|---|---|---|
| 1 | **Timing is data, not control flow** | the edge queue. Program distance-ahead cannot affect the waveform; PIO's timing is a property of every individual program |
| 2 | **One time base, both directions** | capture is the queue backwards. Five features from one block: emulation, logic analyser, auto-discovery, replay, and receive |
| 3 | **Capture is the receiver** | no second sequencer for full duplex. PIO spends a whole state machine here -- a measurable area win |
| 4 | **Polymorphic triggers** | time *or* edge in one queue, so master and slave are the same mechanism. PIO cannot be a fast slave at all |
| 5 | **Transform pipeline replaces the host CPU** | standalone USB/CAN. PIO-USB is a famous hack precisely because a Cortex-M0+ must do the CRC |
| 6 | **Seven verbs across twelve protocol roles** | every extension was a field, value or pseudo-pin -- never an instruction |

Claim 6 is the one to lead with in a writeup: **five rounds of iteration across nine
protocols and eleven roles added zero instructions.** That is evidence the ISA was derived
rather than designed, which is exactly what the "derive from protocols" method was for.

### Where it is genuinely weaker than PIO

Honest list, because a judge will find these anyway:

- **One sequencer.** PIO has eight state machines. Running two unrelated protocols at once
  is not possible here (capture-as-receiver covers full duplex of *one* protocol, not two
  independent ones).
- **Fast clock-followers.** Edge triggers fix throughput, but a protocol needing a decision
  *every bit* while following an external fast clock still syncs per bit.
- **No arithmetic.** Deliberate, and the host covers it -- but it is a limit.
- **Ethernet RX.** Out of scope, stated.

---

## 7. State after five rounds

**Seven verbs. Twelve protocol roles. ~41% of the die.**

    SET  SHIFT  LOAD  SETC  BRNZ  BRPIN  WAITPIN

| round | changes |
|---|---|
| 1 | sync rule; 2 counters; pin + `sample_pin` in the queue entry; throughput rule; capture-as-receiver; `SET pin,Z` |
| 2 | polymorphic triggers; config-space `SET`; `LOAD` source field; pseudo-pins |
| 3 | streaming flag; no ALU; queue depth; no `CALL`/`RET` |
| 4 | transform pipeline + order; area budget; 50 MHz |
| 5 | **`chain` flag**; **`now` register**; capture trigger + circular buffer; transform config; depth decision |

### Genuinely remaining

1. **Write the RTL.** Every remaining unknown is now an implementation detail rather than an
   architectural question.
2. **Verify the area estimate** by synthesising the sequencer -- the one block whose cost is
   a guess rather than a measurement.
