# Closing 50 MHz at all corners: a cross-disciplinary redesign of the fire path

## STATUS: SOLVED — setup+hold GREEN at all three PVT corners @50 MHz (slow +3.35 ns)

The slow-corner violation that sat at **−20.2 ns** (un-tuned) → **−4.49** (registered head + PD) is
**closed**. Final routed STA @50 MHz / 6×4, IHP sg13g2: **fast +10.01, typ +8.73, slow +3.57 ns
setup — all positive; hold positive at all three; 0 slew/cap; DRC/LVS clean; the required `timing_signoff`
gate returns PASS.** Two architectural moves did it,
after a documented dead-end (the distributed output-compare, refuted below):
1. **Sorted shift-register PIFO** (replaced the 16-way min-select *tree*, which the routed
   worst-path analysis proved was the real wall — all top-20 worst endpoints were the registered
   head payload, not the fire broadcast). cell[0] is always the min → no tree, no payload mux;
   pop = shift, insert = parallel compare-and-shift. Slow −4.53 → −0.32.
2. **Precomputed `due` ("differential" countdown)** — the PIFO exports `next_head_key`; the SoC
   registers `due_r = ~(tb_next − next_head_key)[31]` a cycle ahead, taking the 32-bit subtract OFF
   the fire path (edge-exact: same fire tick). Slow −0.32 → **+0.79**.
3. **`any_valid = cell[0].valid`** (packed invariant, proven) removed the last slow `nor4`
   reduction. Slow +0.79 → **+3.35**; slew violations 7 → 2.

Fully re-verified on the new architecture: 20k-op differential (reference rewritten for the
sorted/1-cycle semantics) + seeded stress, mutation 5/5, a NEW unbounded z3 proof
(`pifo_sorted_z3`: invariant inductive, head=min, occupancy exact), all SoC tbs, pulse/clocked
loopback on RTL+gate-netlist, 4-thread mt, `dune runtest` (41 protocols), certsound 1M. The
material below is the original design narrative (incl. the refuted distributed approach) kept as
the engineering record.

---

Status (original): **design + staged implementation.** The slow PVT corner is the only remaining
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

   **First attempt (load-priority unit) — reverted.** The initial unit gave the *load* priority
   (`if (load) arm; else if (due) fire`), so when the next appointment's load arrived the cycle a
   pending overdue fire was waiting, the load overwrote the pending value **before it fired** — the
   earlier write was dropped, not merely reordered. Reverted per the test-gate discipline.

5. **Root cause pinned, and FIXED in the unit — no merge or emulator change needed.** Probing the
   *committed* design showed the SETM program **loops**, and each key-batch is a stream of same-pin
   writes that the single fire port *serializes one per cycle* (so all but the first are `late` by
   construction — intrinsic to any one-fire-port design). The central design applies each write at
   its pop cycle, in order, last-wins. The distributed defect was **not** that it needs same-pin
   same-time merging — it was the load-priority **drop**: a pending overdue fire was overwritten by
   the *next batch's* load (one cycle later) before it could apply. The fix is local to the unit:
   **fire the armed value AND accept an arriving load in the SAME cycle** (a 1-deep hold) —
   `if (armed && due) apply; if (load) re-arm; else if (armed && due) idle`. Now a stream arriving
   every cycle fires one-per-cycle with none dropped, so last-writer-wins is preserved exactly. No
   insert-merge, no compile-time coalescing, no emulator change. (An issue-time PIFO-insert merge
   was considered and is *not* needed — kept here only as the superseded alternative.)

   **Integration DONE (functional) and verified across the whole suite.** The fixed unit is inlined
   into `pe_soc.v` as a per-pin generate block (self-contained — *no* build/source-list change
   anywhere), each pin holding its own `(ft, value, drive)` in registers and firing on a LOCAL
   `tb − ft` compare; the pop + `late` telemetry stay central (bit-identical). All green with the
   redesign integrated: the whole-chip tbs (`setm` `later-wins` now `0x9`, `wrap`, `a13`, `a3`,
   `a11`, `reprog`, `bridge`, `e19`); `pulse_loopback` 10/10 and `loopback` 6/6 on **RTL and the
   yosys GATE NETLIST**; the 4-thread concurrency (`mt`: A8/C9/B4/E7); the canonical OCaml/z3 suite
   (E10/DSL/execsim/fuzz/isaref + A1/A2/A5/E2) 11/11; `certsound` over 1,000,000 programs (0 late);
   `pifo_diff` 20k; mutation 5/5. The standalone `rtl/out_compare_unit.v` + its tb carry the same
   fixed unit as a validated reference.

**Status:** the distributed output-compare redesign is **functionally integrated and fully
verified** (full suite + gate netlist green). Whether it **closes the slow corner at 50 MHz** is a
routed question, and the first routed harden gave a decisive, instructive answer.

### Routed result #1 (shared `tb`) — a negative result with a clean physical cause
First `tt_tool --harden` of the integrated design: **slow setup WS −5.81 ns** (typ +3.78, fast
+9.42) — *worse* than the central design's −4.49. The slow worst path starts at the **time base**
(`tb[9]`). Root cause: I had kept the single shared 32-bit `tb` and let it **fan out to all 16
per-pin compares** — i.e. I replaced a *1-bit* `fire` broadcast with a *32-bit* `tb` broadcast
(32× wider). That is the opposite of the goal: on silicon the expensive thing is distributing the
**time base** to every actuator, not the trigger. (This is the concrete on-chip meaning of the
"ε=0 is free" claim being naïve if you *broadcast* the counter instead of *replicating* it.)

### Routed result #2 (replicate the counter) at 4×4 — an AREA (not timing) overflow → go to 6×4
The theory-correct fix is to give each unit its **own free-running `tb_local`** (counts under the
same clock/reset/start → bit-identical, ε = 0; no wide net crosses the die, only 1-bit
`started`/`seq_clear`). Functionally still edge-exact (setm/wrap/a13/a3/a11 PASS; pulse_loopback
10/10 RTL+netlist). At **4×4** the re-harden **failed at detailed placement (DPL-0036)** — the 16
local 32-bit counters (~512 extra flops + 16 incrementers, on top of the 16 per-pin 32-bit `ftr`
registers) **overflow the 4×4 die**. Crucially this is an **area** failure, not a timing one — and
**our budget is 6×4, not 4×4.** The 4×4 density target is what made the earlier central-design 6×4
experiment *worse* (a bigger die lengthened the **broadcast** net); but the replicated-counter
design has **no broadcast** — its critical path is the per-pin *local* compare — so a larger die
gives it the room for the counters **without** lengthening any critical net. So the right move is
to recenter the design on **6×4** (the actual allowed budget) and re-measure.

### Routed result #3 — distributed (replicated counter) at 6×4: fits, but WORSE, and it reveals the real wall
Regenerated `user_config` for the true 6×4 die (`1289.28 × 710.64`, ~51% more area — note:
`--harden` reads the committed `user_config.json`, so a tile change needs `--create-user-config`
first, else it silently re-runs 4×4). The distributed design now **fits** at 6×4 (detailed
placement passes — the DPL-0036 was pure area). Routed slow: **−6.14 ns** — *worse* than both the
4×4 shared-tb (−5.81) and the central design (−4.49). And the slow worst path is the decisive clue:
it runs **`head_key[12] → … → head_key[17]`** — i.e. the **PIFO 32-bit, 16-way min-select tree**
(≈146 cells of comparators that recompute the registered head every cycle), *not* the
output-compare at all.

### THE key finding — the slow corner has TWO co-limiting deep paths, and distribution only moves between them
The 50 MHz slow-corner wall is not a single net. There are (at least) two paths of comparable
magnitude:
1. the central **fire broadcast** (center → 16 perimeter pad registers), ≈ −4.5 ns in the central
   design — what we had been attacking; and
2. the **PIFO min-select tree** over 32-bit keys (16-way argmin, ≈146 logic levels when routed),
   which sits just behind it and becomes the worst path (≈ −6 ns, congestion-aggravated) the moment
   the broadcast is removed.

So the distributed output-compare, even done "right" (replicated counters, ε=0, fits at 6×4),
**cannot close slow**: removing the broadcast just exposes the min-select wall, and the 16 extra
units' area *worsens* it via congestion. Geometrically there is also no free lunch — *something*
timing-relevant must cross center→perimeter each cycle (the fire bit, centrally; or the 32-bit time
base / counter area, if distributed), and the distributed thing is wider or costlier. **This is a
clean, data-backed refutation of the single-lever hope**: 50 MHz-at-slow needs BOTH the
center→perimeter traversal *and* the min-select tree pipelined, which is a two-front change to the
correctness-critical queue, not a drop-in.

### Routed result #4 (Front-2 relay register) at 6×4 — exposes the min-select, doesn't net-help
Front 2, first form: register the fire decision + payload one cycle (a latency-insensitive relay),
uniform **+1** output latency. Functionally clean — the suite passes, and `pulse_loopback` passes at
all 5 positions with `+PIPE=2` (the latency is a *uniform constant*, absorbed by the existing
calibration; pulse widths preserved exactly — NOT the non-uniform break the earlier early-fire
retiming had). Routed slow: **−5.13 ns**, worst path now `tb → head_mask[6]` — i.e. the broadcast
dropped off the top (the relay did push it down) and **the min-select re-emerged as the wall**,
congestion-aggravated. Net: slightly worse than central, because a *single central* relay doesn't
split the 1→16 center→perimeter fanout (it just moves the register to the net's root), while its
extra logic nudges the min-select path up. Reverted. Lesson: splitting the broadcast needs
*distributed* (per-region) relays — which brings back the congestion that worsens the min-select.
Confirms, from a second direction, that the two paths are **congestion-coupled**.

**Decision for the submission.** Keep the **central design** (best measured across 5 routed hardens:
routed slow −4.49 at 4×4 / −4.69 at 6×4; 50 MHz MET at typ + fast). Every architectural addition
tried (distributed units ×3, relay ×1) congests the min-select and nets *worse*. The distributed
output-compare and the relay are preserved as documented, fully-verified explorations (git history;
the tb-validated `rtl/out_compare_unit.v`; routed results archived in `docs/timing_runs/`). The
`timing_signoff` gate stays **honestly red at slow-50 MHz** — never force-greened. Options:
- **Ship 50 MHz typ/fast** with the slow-corner caveat (both realistic corners MET with margin);
- **~37 MHz PVT-safe clock** — closes all three corners with margin, one-line adjustable TT change;
- **Two-front core redesign (weeks).** The only path to 50 MHz-all-corners, now precisely scoped:
  - **Front 1 — pipeline the PIFO min-select tree** (`rtl/pifo.ml`). Split the 4-level reduce into
    2 stages (16→4 registered, then 4→1), halving the per-cycle comparator depth. Head becomes valid
    2 cycles after a change; absorbed by queue look-ahead like the registered-head was. **The hazard
    (must be solved):** `eff_valid` masks the popped slot via `head_idx_r`, but with a 2-stage pipe
    the post-pop head appears 2 cycles later — so the popped appointment would linger at the head one
    extra cycle (double-fire / drop) unless **in-flight pops are threaded through the pipeline** (the
    pop-mask propagated across both stages, or a 1-entry bypass that shadows a just-popped head). This
    is a correctness-critical change to the formally-verified queue; it must re-pass `pifo_diff` (20k),
    mutation (5/5), `minsel_z3`, `pifo_z3`, and the `sby` k-induction/BMC before it is trusted.
  - **Front 2 — split the fire→pin broadcast with GROUPED relays**, not one central relay: e.g. 4
    regional relay registers (4 pins each), placed in-region, so the long wire is split into
    center→region + region→pins, at ¼ the area of the 16-unit per-pin design (less congestion).
    Uniform +1 latency (constant `+PIPE`, matched in the emulator's output-latency model + the
    exact-cycle tbs, then re-pass the differential fuzz). Reactive `WAITPIN`-on-own-output stays exact
    because the latency is a uniform constant (verified on `pulse_loopback` with `PIPE=2`).
  - Both fronts add 1 cycle of output latency each (+2 total), absorbed by look-ahead. Neither is
    attempted unattended — they are deliberate, sign-off-gated changes to the verified core.

### Verification (keep ONLY if ALL pass — edge-exact means they pass UNCHANGED)
`pifo_diff_tb` (20k) + `pifo_mutation` (PIFO interface unchanged in behaviour); the full
edge-timing suite `wrap`/`setm`/`a3`/`a13`/`pulse_loopback` + fuzz (RTL==emu) + certsound
(every edge bit/cycle-identical — a failure is a bug, fix or revert, never re-baseline);
`wrap_safe_time_z3` (same serial compare, now maintained incrementally); then gds
`timing_signoff` to confirm slow closes at 50 MHz. The gate stays honestly red until a
corner genuinely passes.

## DEFINITIVE diagnosis (corrects the two-front framing above) — it is the min-select, coupled to the subtract
After the distributed/relay hardens, I read the *central* design's worst-path endpoints directly, and the
earlier "broadcast is the worst path" premise was **wrong**. In the central 6×4 harden, **all top-20 worst
setup endpoints are the PIFO head payload** — `head_mask` (10), `head_values` (7), `head_mode` (2),
`head_kind` (1); **zero are pins.** The fire→pin broadcast is not even in the top 20. The real −4.53 path is:

> `tb` → (SoC) 32-bit `tb − head_key` subtract → `due`/`fire` → (into PIFO) `pop` → `eff_valid` pop-mask
> → 16-way 32-bit min-select **tree** → payload mux → `head_*_r`.

i.e. the time-base subtract is **in series with** the min-select tree in one cycle. That single coupled path
is the slow-corner wall — not the broadcast, and not two independent fronts.

### Everything simple was tried and refuted (the full routed ledger — 6 hardens)
| # | change | tile | slow WS | why it failed |
|---|---|---|---|---|
| 0 | central (SUBMISSION) | 6×4 | **−4.53** | baseline; subtract+min-select coupled path |
| 1 | distributed, shared `tb` | 4×4 | −5.81 | 1-bit fire broadcast → 32-bit tb broadcast |
| 2 | distributed, replicated counters | 4×4 | DPL fail | +512 flops overflow 4×4 (area) |
| 3 | distributed, replicated counters | 6×4 | −6.14 | fits; min-select exposed + congested |
| 4 | Front-2 relay (register pin-write) | 6×4 | −5.13 | splits the *broadcast*, not the subtract→tree path |
| 5 | payload-carry through tree | 6×4 | **−7.41** | carrying 34 bits × 4 levels *widens* the tree — worse than the 16:1 mux it removed |
| — | register-pop (split subtract from tree) | — | (analysis) | **double-pops**: `fire` is a level + delayed pop makes the lingering head fire twice |

### The one correct fix — a TOP-2 pipelined min-select (the focused, multi-day next step)
The subtract→pop→tree must be same-cycle for single-pop correctness (register-pop double-pops), and the tree
itself is the depth. The fix that breaks the coupling *without* breaking single-pop: **maintain the top two
entries (head + next) in registers.** On a pop, *promote* `next → head` (a cheap register move on the
critical `subtract → fire → promote` path — short), and recompute the new `next` (and the 2nd-best) from the
full 16-way tree **in the background, pipelined over 2 cycles** (off the critical path, since `next` isn't
needed until the cycle after the next pop). This is the MCU/output-compare "a few channels ready, refill
behind" pattern applied to the queue head.
- **Critical path after:** `tb − head_key` subtract → `fire` → promote (register move). The 16-way tree +
  payload mux move off-critical (pipelined), so the −4.53 path is cut roughly in half.
- **Correctness obligations (why it is multi-day, not a drop-in):** an insert with a key smaller than the
  current `head`/`next` must slot into the top-2 correctly; the pipelined refill must keep up with 1 pop/cycle
  (serialized same-time appointments — the SETM later-wins pattern); ties break by issue order across the
  head/next/tree boundary. It must re-pass `pifo_diff` (20k), `pifo_mutation` (5/5), `minsel_z3`, `pifo_z3`,
  and the `sby` k-induction/BMC — the queue is the formally-verified core, so this is a deliberate,
  sign-off-gated redesign, scoped here precisely and **not** attempted unattended in a rushed session.

**Session outcome:** the slow-corner bottleneck is now *exactly* located (subtract-in-series-with-min-select,
terminating at the head payload), every simple lever is refuted with a specific routed/analytic reason, and
the one correct fix (top-2 pipelined min-select) is precisely designed with its proof obligations. The
submission stays central@6×4 (−4.53, 50 MHz MET typ+fast), gate honestly red at slow-50 MHz. The 6 routed
runs are archived in `docs/timing_runs/`.

## Sources
- PTP / IEEE 1588 timing-accurate actuation; "act at T" future-timestamp + actuator-delay
  lead-time compensation (industrial automation, precision-agriculture control).
- Google TrueTime / Spanner (bounded clock-uncertainty ε as a first-class interval).
- NASPI synchrophasors / PMUs (GPS-locked local clocks; absolute time as an event descriptor).
- GALS + latency-insensitive design (pipeline cross-die interconnect, preserve behaviour).
- GPIOCP (DATE 2017) + MCU output-compare (per-channel pin-local compare→drive, fixed 1-cycle).
