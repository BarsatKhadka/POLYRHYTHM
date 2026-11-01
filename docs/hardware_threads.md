# A8 -- Hardware threads (design note)

Status: DESIGN (RTL pending). The largest ISA-v2-era structural change, and the
one that unlocks the headline concurrency story: C9 (UART+SPI+I2C at once), B4/E7
(provable temporal isolation), G3/G4 (scaling studies). Same design-first approach
as `docs/atomic_multipin.md` (A2) and `docs/input_appointments.md` (A3).

## 1. Goal

Run **N independent program contexts** (threads; N=4 suggested) that issue into the
**one shared appointment queue**, each confined to its **own pins** and guaranteed
its **own share of the queue**, so that:

* several protocols run truly concurrently (each thread emits/recognises one), and
* **one thread cannot change another's pin timing** -- the non-interference result
  that distinguishes the decoupled-appointment-queue architecture from a bank of
  independent per-pin timers (a PIO-style design has no shared time-ordered queue;
  ours shares it and still proves isolation).

## 2. What is replicated vs shared

Replicated per thread (the sequencer's architectural state, today in `lib/seq`):
`pc`, `shifter` (accumulator), `ctr_a`/`ctr_b`, `now`, `msb_first`, `shiftw`,
`fetch_phase`, `stalled`. ~80 flops/thread; N=4 ≈ 4x the sequencer state.

Shared (one instance): the **PIFO** (the appointment queue), the **time base**
(`tb`), the **pin driver** (`pins`/`uio_oe`), the **RX path** (A3/A4), and the
**program memory** -- partitioned into N regions by a per-thread base address
(512-word memory -> N x 512/N; the fetch address is `base[t] + pc[t]`).

The time base and the firing are *global*: appointments fire by time, not by
thread. This is the point -- threads interleave in time on the same queue.

## 3. Thread scheduling (issue arbitration)

The sequencer already uses a two-phase fetch (2 cycles/instruction). With N threads
we **round-robin the issue slot**: a thread pointer `cur` advances each execute
phase, so thread `t` executes one instruction every N execute phases. Effective
per-thread issue rate = (1 / 2N) instructions/cycle (e.g. N=4 @50 MHz -> ~6.25 M
appointments/s/thread, 25 M aggregate -- unchanged aggregate, divided fairly).

A thread that stalls (backpressure, or WAITPIN) yields its slot; round-robin skips
it so a blocked thread does not waste the issue bandwidth. A thread whose quota is
exhausted (see below) also yields until a slot frees.

## 4. Pin ownership (the isolation mechanism)

Each thread `t` has a 16-bit **ownership mask** `own[t]` (config-loaded, e.g. via a
reserved `SET cfg` per thread at load time; the masks must be **disjoint** --
checked at load, a load-time error otherwise). At issue, a thread's appointment
mask is **intersected with its ownership mask** in hardware:

```
ins_mask_effective = q_mask & own[cur]      // a thread physically cannot drive others' pins
```

So a buggy or hostile thread B can only ever move its own pins; thread A's pins are
driven solely by A's appointments. Combined with disjoint masks, the pin driver's
masked write (A2) means A's and B's writes never collide. (A SAMPLE/TSTAMP from a
thread is likewise confined to reading -- ownership can gate which pins a thread may
sample, or sampling may be shared; v1 confines sampling to owned pins for symmetry.)

## 5. Reserved queue quota (no starvation)

The 16-entry PIFO is partitioned by a **reserved quota** `quota[t]` (e.g. 4 each for
N=4), with any slack shared first-come. The insert logic tracks per-thread occupancy
`occ[t]` and refuses a thread's insert only when **both** the queue is full **and**
that thread is already at/above its quota -- i.e. a thread is always allowed to
insert while `occ[t] < quota[t]`, regardless of how full the others have made the
queue. This guarantees each thread can always make progress on its own schedule.

`q_ready` (backpressure to the sequencer) becomes per-thread:
`q_ready[t] = free_found & (occ[t] < quota[t] | total_free > sum_of_others_reserved)`.

## 6. Non-interference theorem (B4 / E7 -- the headline)

**Claim.** For any two programs P_B, P_B' in thread B (and the same program in thread
A), thread A's pin waveform is identical.

**Why it holds, by construction:**
1. *Spatial:* `own[A] ∩ own[B] = ∅` and masks are intersected at issue, so B's
   appointments never touch A's pins (A2 masked write on disjoint bits commutes).
2. *Temporal / no starvation:* A's `occ[A] < quota[A]` insert is always accepted, so
   B can never delay A's appointment from entering the queue.
3. *Firing is by time, not thread:* the PIFO fires the earliest key; A's appointment
   at time `t` is due at `tb=t` independent of B's entries (same-time ties touch
   disjoint pins, so order is irrelevant to A's pins).
Therefore A's `pins & own[A]` trajectory is a function of A's program and inputs
only. **Proof method (E7):** self-composition / 2-safety -- instantiate two copies
of the SoC, same A-program, different B-programs, assert `pins & own[A]` equal every
cycle; discharge by BMC for the shipped N/quota over a bounded horizon, and by a
z3 model of the insert/fire arbitration for the unbounded argument (as A5 did for
backpressure). A negative control (remove the mask intersection) must FAIL.

## 7. Verification plan

* Emulator: `lib/emu` gains N contexts + the round-robin + per-thread `own`/`quota`;
  `Emu.run` returns per-thread events merged -- the golden model for the differential.
* Differential/fuzz: extend `test/fuzz` to N random thread programs; RTL (N-context
  sequencer in Cyclesim) == emulator on the merged appointment stream.
* SoC testbench (`rtl/pe_soc_a8_tb.v`): load 3 threads (UART TX, SPI, I2C) with
  disjoint pins, run, and decode all three output streams independently in one run
  -> **C9**. Add a 4th at max rate for the stress point.
* Isolation (E7): the self-composition harness above (B4), plus a z3 arbitration
  model (no starvation, fair progress).
* Scaling (G3/G4): sweep N ∈ {1,2,4,8} and quota, record area/freq (same flow as G1)
  vs a per-pin-timer baseline (`docs/pio_baseline.md`).

## 8. Cost & risks

* Area: ~N x sequencer state (N=4 ≈ +40k um2) + arbitration/quota logic; SoC est.
  ~360k um2 at 4x4 (~60% density) -- fits, tightening. The scaling study (G3) picks
  the shipped N; 8x4 (A14) buys headroom if the template ships.
* Timing: the round-robin mux on the fetch/issue path adds a small amount of logic;
  the PIFO critical path (min-select tree) is unchanged (still one shared queue).
* Risk: the per-thread quota/`q_ready` logic is the subtle part -- it is exactly
  what the isolation proof targets, so it is proven, not just tested.
* Scope for v1: fixed, load-time-configured disjoint masks and equal quotas (no
  dynamic re-partition); that is enough for C9 and the isolation theorem. Dynamic
  partitioning and inter-thread signalling are explicitly out of v1.
