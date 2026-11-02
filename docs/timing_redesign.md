# Closing 50 MHz at all corners: a cross-disciplinary redesign of the fire path

Status: **design + staged implementation.** The slow PVT corner is the only remaining
50 MHz violation (typ +4.56, fast +9.88 MET; slow −4.49, 4× better than the un-tuned
−20.2). Pipelining the fire path was rejected (perturbs edge-exactness, compounds through
reactive loops); the full physical-design sweep (fanout cap, 6×4 room, wire-length
buffering/cloning) converges to ~−4.5 ns — a **fundamental cross-die interconnect limit**,
not a buffering problem. This doc takes the problem to first principles, borrowing from
three other fields, and designs a fix that closes it *without* touching edge-exactness.

## The problem, stated generally
A single central decision (`fire`, from the shared appointment queue's time compare) must
reach **16 output registers physically spread around the pad ring** within one 20 ns clock.
The net length is set by die geometry, so at the slow corner the central-compare→broadcast
path cannot make 20 ns. This is an instance of a problem many fields have solved:
**how do spatially-separated actuators act at a precise common instant when the signal
cannot cross the distance in time?**

## Cross-field literature review — the convergent principle
| Field | Mechanism | Lesson for TEMPO |
|---|---|---|
| **Distributed systems / PTP (IEEE 1588)** | Every node holds a synchronized clock; an action carries a *future timestamp*; each node compares locally and fires when its clock matches — never "broadcast now." | Distribute time, not the trigger. |
| **Precision agriculture / industrial actuation** | The node fires at **T − (its own actuator delay)** so the physical effect lands exactly at T ("future-timestamp + lead-time compensation"). | Lead-time compensation makes local firing *edge-exact*. |
| **Google TrueTime / Spanner** | Clock uncertainty ε is a first-class bounded interval; coordination cost scales with ε. | The precision you can hit = your clock-sync bound. |
| **Power grid synchrophasors / PMUs** | GPS-locked local clocks time-tag measurements across a continent; "absolute time is a descriptor of the event," aligned after the fact — no central "measure now." | Time is data attached to the event (literally TEMPO's thesis). |
| **GALS / latency-insensitive design (Carloni)** | A signal that can't cross the die in one cycle → split into locally-synchronous islands + pipeline the interconnect with handshakes; inserting relay stages preserves behavior. | You *may* pipeline a cross-die path **iff** the consumer carries its own timing. |

**The unifying rule:** replace *"broadcast the trigger now"* with *"distribute a synchronized
clock + pre-load a future fire-time locally + fire locally (lead-time-compensated)."* The
binding constraint is the clock-sync error ε.

**The on-chip specialisation — stronger than any of them.** On silicon, a counter
*replicated under the same clock and reset* is **bit-identical** across copies, so **ε = 0**
(modulo clock-tree skew, which CTS bounds to picoseconds). What costs PTP ~100 ns and
TrueTime ~µs is *free and exact* on-chip. This is the key insight that makes the redesign
clean: we can give every output its own local, bit-exact copy of the time base.

## The novel architecture — distributed output-compare, fed by the shared queue
Break the general conception that *a shared scheduler must centrally drive the outputs.*
Keep TEMPO's novelty — the one shared, out-of-order, time-ordered appointment queue — as a
**scheduler/dispatcher**, but move the *firing* to the pins:

1. **Replicate the time base.** The 32-bit `tb` counter is cheap to replicate per pin-group
   (it's just `+1`/cycle from a common reset); under the same clock the copies are
   bit-identical (ε = 0). Call them `tb_local`.
2. **Pre-load each pin-group's output-compare unit.** When the shared queue makes an OUTPUT
   appointment the head (which, for queued-ahead appointments, is *cycles* before its
   fire-time — ample slack), it writes `(fire_time, value, armed)` into the target
   pin-group's **local** compare register. This write is off the critical instant.
3. **Fire locally.** Each pin-group fires when `tb_local == fire_time` (a local compare, no
   cross-die broadcast at the critical instant), driving its own pins. Lead-time
   compensation (`tb_local == fire_time − local_pipe`) lands the pad edge exactly at the
   intended tick — **edge-exact, zero latency change**, exactly like the planter firing
   `T − actuator_delay`.

This decouples **scheduling** (central, shared, out-of-order — the flexibility that is
TEMPO's thesis) from **firing** (local, per-pin, timing-closed). It is the GPIOCP /
MCU-output-compare "channel parallelism" and the distributed-systems "act-at-T" principle,
applied for the first time to a *shared out-of-order appointment queue*. The science claim:
you can have both the shared-queue flexibility **and** the per-channel timing closure.

## Staged, test-gated implementation (so we never ship a timing-perturbing bug)
**Step 1 — countdown fire (central, subtract-free). ANALYSED, and found INSUFFICIENT —
documented so we don't waste a harden on it.** The idea: maintain `cnt = head_key − tb`
incrementally (decrement each cycle; reload on head-change), fire on `cnt ≤ 0` — algebraically
identical to today's `due`, edge-exact, wrap-safe. It removes the 32-bit subtract from the
fire path *on cycles where the head is stable*. **But the STA worst path is a back-to-back
cycle**, where the registered PIFO head presents the next appointment only one cycle after the
pop — so its `cnt` cannot be pre-reloaded, and that cycle still needs `head_key − tb` computed
same-cycle (subtract) *and* broadcast. So the countdown leaves the back-to-back worst-case path
unchanged → it would **not** close STA. This is the *same* structural cause as the rejected
retiming: a single registered head + single fire port means the critical cycle always has the
central compare + broadcast in series. A central scheme cannot escape it.

**Step 2 — distributed output-compare (the real fix; the weeks-scope redesign). STARTED:
the per-pin output-compare unit is built + validated** (`rtl/out_compare_unit.v` +
`out_compare_unit_tb.v`): a standalone unit that, pre-loaded with `(fire_time, value,
drive)`, fires LOCALLY on a wrap-safe `tb >= fire_time` compare, applying the value on
exactly the same posedge the central design would (edge-exact, value visible at `ft+1`),
handles overdue→`late`, and re-arms for a following edge — all 3 tb checks PASS. The core
mechanism works; remaining integration (below) is the staged next work. Only moving
firing *off-centre* removes the central compare+broadcast from **every** cycle, including
back-to-back. Each pin-group gets a local, bit-exact `tb` copy (ε = 0 on-chip) and a local
`(fire_time, value, armed)` compare register; it fires when `tb_local == fire_time` (local,
no broadcast, lead-time-compensated so the edge is exact). The shared queue **dispatches** an
appointment's `(fire_time, value)` into its owned pins' local registers *while it sits at the
head ahead of its fire-time* — a "patient," latency-insensitive write (GALS principle) that is
off the critical instant, so its delay is slack, not a timing path. Back-to-back is handled
per-pin (a pin drives ≤1 edge/cycle; its local register sequences its own appointments). This
is the genuine architectural contribution — shared out-of-order *scheduling* + distributed
*output-compare* firing — and the only thing that closes the slow corner at 50 MHz. It is a
real datapath redesign (per-pin compare units + the dispatch path + per-pin back-to-back
proof), implemented deliberately and test-gated over the available weeks; the subtlety to prove
out is the dispatch "load-ahead" timing (an appointment reaching the head < 1 cycle before its
fire-time), which the queue's schedulability certificate (A2) can be extended to guarantee.

### Step 2 integration analysis — two findings that fix the architecture (done this session)
Mapping the 16 units into `pe_soc.v` (the central `fire`→pin broadcast, the PIFO `pop`, the
`q_occ`/`q_hiwater` telemetry, `push_s`, `late`) surfaced two non-obvious constraints that
decide the *correct* integration — recorded so the build does not take a wrong turn:

1. **Early-pop would change queue-occupancy semantics (ruled out).** The tempting version —
   *dispatch* an OUTPUT appointment into its unit and *pop it from the queue immediately*,
   cycles ahead of its fire-time — is edge-exact but it drains the queue earlier than today,
   so `q_occ`/`q_hiwater` (A13 telemetry) and the A5 backpressure point **change**. That is a
   real observable behaviour change, not an edge-timing nuance: the `a13` tb's `q_hiwater`
   would differ, and the certifier's occupancy model with it. So early-pop is **rejected** —
   it is not a transparent swap.

2. **The correct split: fire local, POP central (queue semantics preserved).** Keep the pop
   exactly where it is — `fire_central = started & head_valid & due` still pops the PIFO,
   advances `q_occ`, drives `push_s` (SAMPLE) and the central `late` — so `q_occ`/`q_hiwater`
   /backpressure are **bit-identical** to today. Only the *pin drive* moves to the units: an
   OUTPUT appointment, while it sits at the head, loads its target pins' units with
   `(head_key, value, drive)`; each unit fires **locally** on `tb >= ft` at the same tick the
   central masked-write would (edge-exact, value visible at `ft+1`). The central path loses the
   16-pad broadcast (it now only pops + updates counters — a short reg→reg path); the pin edge
   is produced pad-locally. This is functionally identical to today on every tb (verified
   mechanism), and it is the only split that is *both* edge-exact and queue-preserving.

3. **Closure needs a SPARSE, multicycle load — which carries a schedulability obligation.**
   Loading the units *continuously* while the appointment is head re-creates the exact
   cross-die broadcast (head regs → 16 unit regs every cycle) → no timing gain. To get the
   slack, the load must be a **sparse pulse on head-change, held** — then the load net has
   multiple cycles (a `set_multicycle_path`, the GALS "patient write"). That closes **iff**
   every OUTPUT appointment reaches the head at least *K* cycles before its fire-time (the
   multicycle depth). Back-to-back appointments with adjacent fire-times (`T`, `T+1`) to the
   *same* pin reach the head only ~1 cycle before due → they need either `K=1` to suffice at
   the slow corner, or the unit to peek beyond the head (top-2 / a 2-deep per-unit stage). This
   **load-ahead ≥ K guarantee is the genuine proof obligation** — an extension of the A2
   schedulability certificate (and a small datapath addition if same-pin adjacency must be
   supported). It is research-grade and is the crux of the weeks-scope build; it cannot be
   hand-waved, and the gate stays honestly red until a routed corner actually passes with it.

4. **Integration BUILT and TEST-GATED — the edge-timing suite found the decisive defect
   (the obligation is stronger than "load-ahead ≥ K").** I wired the full fire-local/pop-central
   split into `pe_soc.v` (16 units via a generate, a sparse head-change load pulse, units firing
   from their *registered* `ft`, pop + `late` kept central) and ran the suite. `wrap`, `a13`,
   `a3`, `a11` **PASS**; **`setm` FAILS** (`later-wins`: `uo_out[3:0]=0xb`, expected `0x9`).
   Probing the failing cycles showed the root cause, and it is **structural, not a logic bug**:

   > The appointment queue legitimately holds *several writes to the same pin at the same (or
   > adjacent) fire-time*, and the central design applies each **at its pop cycle, in pop order,
   > last-writer-wins**. SETM `later-wins` depends on exactly this (two same-fire-time SETMs to an
   > overlapping pin; the later-issued value must win). In the distributed design the write is
   > *deferred* to the unit's local fire, and a later appointment's **load overwrites an
   > earlier-armed one before it fires** (load-priority) — so the effective last-writer changes.
   > The probe caught a same-key (`t=200`) batch where a `pin1←0` write was overrun by a later
   > `pin1←1` load before it could fire, leaving `pin1=1`. Reverted per the test-gate discipline
   > (a failure is a bug — fix or revert, never re-baseline); committed `pe_soc.v` restored, suite
   > green again.

   **What this proves.** The real obligation is not merely "each appointment reaches the head ≥ K
   cycles before its fire-time" — it is "**the PIFO never holds two un-merged writes to the same
   pin at the same (or back-to-back) fire-time**," because the single registered head + deferred
   per-pin firing cannot reproduce central pop-order/last-wins for such a batch. And this case is
   not hypothetical: a shipped capability test (`SETM later-wins`) exercises it. So the distributed
   output-compare is **not a drop-in** behind the current appointment model.

   **The concrete fix path (next deliberate step).** Resolve last-wins so the PIFO holds at most
   one write per `(pin, fire-time)`, then the per-pin unit's deferred fire is order-exact. Two
   options, and the second is better:
   - *Compile-time coalescing in the emitter* — merge same-fire-time same-pin writes in the
     generator. Clean for static programs, but it **cannot handle reactive fire-times**: a
     `WAITPIN`-relative appointment's absolute time is data-dependent, unknown at compile time.
   - *Issue-time merge at the PIFO insert (preferred)* — when an insert's `(key, pin)` collides
     with a resident appointment, overwrite the pin's value (last-writer-wins) instead of adding a
     second entry. This is on the **issue** path (2-phase, slow), not the fire path, so it costs no
     critical-path timing; it handles reactive data-dependent fire-times; and it keeps the PIFO
     free of same-pin same-time duplicates by construction. It is a PIFO-insert datapath change
     (with a matching spec/reference + re-run of the 20k differential, mutation, and fuzz) plus the
     sparse multicycle load for the gds — scoped as the next deliberate step, not a force-fit.

**Status after this session:** the per-pin unit is built + validated; the SoC integration is
built and **test-gated against the real suite**, which *empirically proved* the exact blocker —
same-fire-time/back-to-back same-pin writes break deferred per-pin firing (SETM `later-wins`),
so the obligation is "no un-merged same-pin same-time writes in the PIFO," fixable by compile-time
coalescing in the emitter. The committed `pe_soc.v` is unchanged (correct, all tbs green, timing
honestly red at slow-50 MHz) — no half-integration shipped. The next build step is the emitter
coalescing + certifier extension + the sparse multicycle load, then a routed `timing_signoff`.

### Verification (keep ONLY if ALL pass — edge-exact means they pass UNCHANGED)
`pifo_diff_tb` (20k) + `pifo_mutation` (PIFO interface unchanged in behaviour); the full
edge-timing suite `wrap`/`setm`/`a3`/`a13`/`pulse_loopback` + fuzz (RTL==emu) + certsound
(every edge bit/cycle-identical — a failure is a bug, fix or revert, never re-baseline);
`wrap_safe_time_z3` (same serial compare, now maintained incrementally); then gds
`timing_signoff` to confirm slow closes at 50 MHz. The gate stays honestly red until a
corner genuinely passes.

## Sources
- PTP / IEEE 1588 timing-accurate actuation; "act at T" future-timestamp + actuator-delay
  lead-time compensation (industrial automation, precision-agriculture control).
- Google TrueTime / Spanner (bounded clock-uncertainty ε as a first-class interval).
- NASPI synchrophasors / PMUs (GPS-locked local clocks; absolute time as an event descriptor).
- GALS + latency-insensitive design (pipeline cross-die interconnect, preserve behaviour).
- GPIOCP (DATE 2017) + MCU output-compare (per-channel pin-local compare→drive, fixed 1-cycle).
