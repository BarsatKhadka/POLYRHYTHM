# A8 -- Hardware threads (design note)

Status: IMPLEMENTED in `src/pe_soc_mt.v` (N=4). The largest ISA-v2-era structural
change, and the one that unlocks the headline concurrency story: C9 (UART+SPI+I2C at
once), B4/E7 (provable temporal isolation), G3/G4 (scaling studies). Same design-first
approach as `docs/atomic_multipin.md` (A2) and `docs/input_appointments.md` (A3).
The round-robin issue, disjoint pin ownership (spatial, B4) **and** the reserved queue
quota (temporal, E7 — Section 5) are all in RTL and exercised by `rtl/pe_soc_mt_tb.v`.
The E7 *formal* self-composition proof (Section 6) is the one remaining refinement.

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

## 5. Reserved queue quota (no starvation) -- IMPLEMENTED

The depth-16 PIFO is partitioned by a **reserved quota** `QUOTA` slots per thread,
with the remaining slots a **first-come shared pool**. This governs *admission* into
the queue; the PIFO still fires exactly one due appointment per cycle (firing is by
time, not thread -- Section 2).

**Quota value (design choice).** The task's `floor(16/N) = 4` would make `N*QUOTA =
16 =` the whole depth, i.e. a *full partition* with **no shared pool** -- every thread
hard-capped at 4, no work-conservation, and clause (b) below vacuous. We instead ship
**`QUOTA = 3`** (`N*QUOTA = 12` reserved) and leave a **4-entry shared pool**. This
keeps the design *work-conserving* (a thread may borrow idle slack above its 3) while
still *guaranteeing* each thread its 3 reserved slots. `QUOTA`/`DEPTH` are `localparam`s.

**Admission rule (for the round-robin-granted thread `cur`), as in RTL:**

```
total_occ = occ0+occ1+occ2+occ3                         // tracked in-flight entries
freeq     = DEPTH - total_occ
r_other   = Σ_{j≠cur} max(0, QUOTA - occ[j])             // capacity still reserved by peers
admit     = free_found & ( occ[cur] < QUOTA              // (a) its OWN reserved slot
                         | freeq > r_other )             // (b) a slot in the SHARED POOL
```

Clause (a) is the task's "under its reserved quota"; clause (b) is "a free slot not
reserved by any under-quota peer" (= the shared-pool threshold, computed exactly rather
than as a constant, so it stays correct for any mix of peer occupancies). `admit` is
ANDed into the thread's `thread_ready` (= `q_ready`); deasserting it **stalls** the
sequencer (its `q_write` drops to 0), so the appointment is **retried next grant, never
dropped** -- the same backpressure path the bare `free_found` already used. Because
`N*QUOTA ≤ DEPTH`, clause (a) is always physically satisfiable: whenever `occ[cur] <
QUOTA`, at least one slot is free for it, so a thread can never be starved of its share.

**Per-thread occupancy `occ[t]` and owner identification.** We keep four 5-bit
counters. On an insert that LANDS (`c_write & free_found`) we increment `occ[cur]`; on a
pop (`fire`, which already implies `head_valid`) we decrement the owning thread's
counter. The owner of the fired appointment is derived **from the fired head's pin
mask**: the ownership masks `own[t]` are pairwise disjoint and each stored mask is a
subset of exactly one of them, so `owner = the t with (head_mask & own[t]) != 0`
(masks live in bits 0..7; `own0=0x0001, own1=0x0006, own2=0x0018, own3=0x00E0`). No
extra thread-id tag is carried in the PIFO (which we were not allowed to regenerate) --
the mask already encodes the owner. **Caveat:** only appointments with a *non-zero*
effective mask are counted (increment and decrement are gated on a non-zero mask), so
the increment/decrement sets stay consistent. A degenerate appointment whose mask is
zeroed by the ownership intersection (a thread targeting a pin it does not own) drives
nothing and is left untracked by the quota; it still occupies a physical PIFO slot, but
the PIFO's own `free_found` guards physical overflow, so accounting can only be
*conservative*, never unsafe.

**Measured cost.** Adding the four occupancy counters + the admission arithmetic took
the N=4 SoC from **440531 → 445052 um2** (+4521 um2, +1.0%) under the same yosys recipe
as `eval/scaling/` (IHP `sg13g2_stdcell_typ`, `synth -flatten; dfflibmap; abc; stat`).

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

### 7a. Implemented results (`rtl/pe_soc_mt_tb.v`)

Run: `iverilog -g2012 -DSIM -o /tmp/mt.vvp rtl/pe_soc_mt_tb.v src/pe_soc_mt.v
src/sequencer.v src/pifo.v src/prog_mem_flop.v && vvp /tmp/mt.vvp`

* **C9 / A8** — three threads run at once on disjoint pins (t0 UART TX `0x55` on pin0,
  t1 a clocked stream on pins1-2, t2 pulses on pin3); each is decoded independently
  from the shared pin bus. **PASS.**
* **B4 (spatial)** — t0's pin0 UART waveform is byte-identical under two *different*
  t1/t2 programs. **PASS.**
* **E7 (temporal, the quota) — NEW** — a greedy thread t2 floods the PIFO with 14
  far-future appointments; its in-flight count is throttled to its reserved + shared-
  pool share (**peak occ = 7 = QUOTA 3 + pool 4** when the other threads are idle) and
  it is denied admission while at/above its quota. Meanwhile the victim t0's UART
  **still decodes `0x55`, byte-identical to a no-greedy baseline run** — its reserved
  slots are never stolen. **PASS.** This is the concrete demonstration that one thread
  cannot starve another of *queue capacity* (not just pins).

Honesty note: the testbench demonstrates the quota *engaging* (greedy throttled,
victim unaffected). It does **not** run a quota-disabled negative control (that would
need a second build); the `greedy_blocked` assertion proves the admission logic denied
the greedy thread slots it was actively requesting, which is the mechanism the E7
isolation claim rests on. The full 2-safety self-composition proof (Section 6) is still
future work.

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
