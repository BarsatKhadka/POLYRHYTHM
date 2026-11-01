# B9 — Deterministic Replay (design)

> Checklist item **B9**: given a firmware and an input trace, the output trace is
> cycle-exact and reproducible. This document specifies a *record-and-replay* tool.
> It is a **design** — no code changes. It is written against the code as built:
> `lib/emu/emu.ml` (`Emu.run ~input`), `lib/seq/seq.ml` (the RTL sequencer),
> `test/execsim/execsim.ml` (the Cyclesim harness), and the policies in
> `docs/execution_spec.md`. Evidence discipline: every claim cites `file:line`.

## 0. What "replay" means here

A session is fully described by two things:

1. the **firmware** — an `Isa.t array` program (`lib/isa/isa.ml:54`), equivalently its
   encoded 32-bit ROM words `Array.map Isa.encode prog` (`lib/isa/isa.ml:63`);
2. the **input** — the levels present on the 16 protocol pins over time, i.e. exactly
   the argument `input : int -> int -> bool` taken by `Emu.run ?input` (`lib/emu/emu.ml:57`)
   and threaded into the RTL harness as `pin_in = input(pin, now)` (`test/execsim/execsim.ml:68`).

Replay = re-derive `input` from a recorded trace, feed the *same* `input` to both
engines, and assert their output traces (the event / appointment streams) are
bit-identical. Because both engines are pure functions of `(program, input)` (§2),
bit-exactness is a theorem, and the tool is the witness.

## 1. What to record — the trace file format

Two artifacts per session. Both are plain text so a captured session is diffable and
checks into the repo as a regression fixture.

### 1a. Firmware image (`<session>.fw`)

The encoded ROM, one 32-bit word per line in hex, in PC order — this is literally the
`rom` array fed to the RTL (`test/execsim/execsim.ml:81,105`) and, decoded via
`Isa.decode` (`lib/isa/isa.ml:72`), the `Isa.t array` fed to `Emu.run`. A leading
comment carries a digest so a trace cannot be silently paired with the wrong firmware.

```
# pe-chip firmware v1  sha256=<hex-of-concatenated-words>
08550000      # LOAD 0x55
...           # one Isa.encode word per line, hex, PC order
```

### 1b. Input trace (`<session>.trace`)

A header plus one line per **pin change** (not per tick — the line is held between
edges, matching how `Emu.level_at` reconstructs a waveform, `lib/emu/emu.ml:119`):

```
# pe-replay v1  fw=<session>.fw  sha256=<matches .fw header>
idle 1                 # default level for any (pin,t) before its first listed edge
                       # 1 == high == Emu.default_input, lib/emu/emu.ml:55
0    8  0              # tick 0: pin 8 driven low
15   8  1              # tick 15: pin 8 goes high   (the "reactive" cosim stimulus)
...
# <tick> <pin> <value> ; tick non-decreasing; value in {0,1}; blank/# lines ignored
```

Fields: `tick` (decimal, in `tb`/`now` ticks, 16-bit horizon — `docs/execution_spec.md`
§4), `pin` (0..15, matching `pin_in` bit index, `lib/seq/seq.ml:51`), `value` (`0`/`1`;
inputs are sampled as a level, `lib/seq/seq.ml:94`, so only two states are meaningful —
`Z` is an *output* value only, `lib/isa/isa.ml:35`). Ticks are non-decreasing; multiple
pins may change at the same tick (separate lines). `idle` fixes the pre-first-edge level
so the trace is total over all `(pin,t)`.

### 1c. Reconstructing `input` from the trace (the plug point)

The recorded edges become the exact step function both engines consume:

```ocaml
(* edges : (tick * pin * bool) list, sorted by tick; idle : bool *)
let input_of_trace edges ~idle (pin : int) (t : int) : bool =
  List.fold_left
    (fun acc (tk, p, v) -> if p = pin && tk <= t then v else acc)
    idle edges            (* last edge on [pin] with tick <= t; else idle *)
```

This is deliberately the same fold shape as `Emu.level_at` (`lib/emu/emu.ml:119-122`):
"the value of the most recent edge at or before `t`." Capture (recording) is the
inverse — when driving a live/known-master session, log `(t, pin, v)` whenever the
value returned by the master model for a pin changes from the previous tick. The
reactive and recognizer tests already *carry* such masters as closures
(`test/execsim/execsim.ml:133,144-147`); recording is sampling those closures across
`t = 0..tmax` and emitting an edge wherever the level flips.

## 2. Determinism argument (one paragraph)

Both engines are deterministic functions of `(program, input)` with no hidden state.
The emulator is literally a pure function: `Emu.run ~input prog` threads a single
mutable `state` through an in-order PC loop whose only external read is `input pin
s.now` in `BRPIN`/`WAITPIN` (`lib/emu/emu.ml:103,108`); given the same `prog` and the
same `input` closure it returns the same `events`/`appts` every time. The RTL is a
synchronous machine (`lib/seq/seq.ml`, single in-order `pc`, registered state cleared to
known values on reset, `docs/execution_spec.md` §8) driven from the *same* `input` via
`pin_in` (`test/execsim/execsim.ml:68-70`); with identical reset + identical per-cycle
`pin_in` it produces an identical appointment stream. The *only* nondeterminism to pin
down is therefore **when inputs change relative to execution**, and the trace fixes that
by making `input` a total, replayable step function of `(pin, t)` (§1c). Four
execution-spec policies make the two engines agree on *which* `t` each read sees, so the
fixed trace yields bit-identical output: (i) **config binds at enqueue** — appointments
are immutable snapshots, so a queued edge's value can never be retroactively perturbed
(`docs/execution_spec.md` §9; `lib/emu/emu.ml:82-90` / `lib/seq/seq.ml:74-83`); (ii)
**reactive rebase `now <- tb`** keeps the emulator's `now` and the hardware's time base
in lockstep across a `WAITPIN` so post-wait appointments land on the same absolute key
(§7; already mirrored in `test/execsim/execsim.ml:58-78`, which compares *absolute*
fire-times); (iii) **due-or-overdue firing `tb >= head_key`** makes playout a
deterministic one-pop-per-cycle drain in key order, with no silent loss and a defined
order for equal keys (§2/§5); and (iv) a **fixed synchronizer latency** on sampled
inputs once **A6** lands (§10's 2-flop synchronizer with a *published, constant* latency)
so the sample instant is a fixed, modelable offset rather than an analog race. Under
these, output is a pure function of `(firmware, trace)` — hence cycle-exact and
reproducible.

## 3. Replay on both engines (the harness)

Replay reuses the existing co-sim shape in `test/execsim/execsim.ml` verbatim; only the
`~input` source changes from a hand-written closure to `input_of_trace`.

```ocaml
let replay ~fw ~trace =
  let prog  = Array.map Isa.decode (load_fw fw) in          (* Isa.t array for the emulator *)
  let rom   = load_fw fw in                                 (* same words for the RTL ROM    *)
  let input = input_of_trace (load_trace trace) ~idle:true in
  (* RTL: same path as run_rtl_react (execsim.ml:58) — pin_in = input(pin, now_mirror) *)
  let rtl  = run_rtl_react rom ~input in
  (* emulator: the input plugs straight into Emu.run ~input (emu.ml:57) *)
  let gold =
    List.map (fun (e : Emu.event) -> (e.Emu.t, e.pin, if Emu.is_high e.v then 1 else 0))
      (Emu.run ~input prog).Emu.events in
  rtl = gold          (* bit-identical absolute (fire_time, pin, value) triples *)
```

This is exactly `cosim_react` (`test/execsim/execsim.ml:80-88`) with the stimulus coming
from a file instead of a literal lambda. So B9 is not new verification machinery — it is
the differential-fuzzing comparator (E15) with a **recorded, replayable** stimulus
instead of a generated one. Any captured session therefore becomes a permanent
regression fixture: commit `<session>.fw` + `<session>.trace`, and CI re-runs `replay`
and asserts `rtl = gold`. A divergence is a cycle-exactness bug with a minimal,
checked-in reproducer.

### Where the input-trace function plugs in — summary

| Engine | Entry point | How the trace enters |
| --- | --- | --- |
| Emulator | `Emu.run ~input prog` (`lib/emu/emu.ml:57`) | `~input:(input_of_trace edges ~idle)`; read at `BRPIN`/`WAITPIN` via `input pin s.now` (`emu.ml:103,108`) |
| RTL | `run_rtl_react rom ~input` (`test/execsim/execsim.ml:58`) | same `input`; driven as `pin_in` bit `p = input p now_mirror` each cycle (`execsim.ml:68-70`) |

## 4. The one subtlety that most threatens bit-exact replay

**Sample-instant skew between the two time domains.** The emulator samples input at the
*schedule* clock — `input pin s.now` (`lib/emu/emu.ml:103`) — while the hardware samples
at the *execution* cycle in the `tb` domain (`lib/seq/seq.ml:51,94`;
`docs/execution_spec.md` §6 "Model/RTL caveat"). If the recorded line changes value in
the window between the emulator's `now` and the hardware's `tb` for the same reactive
read, the two engines read *different* levels off the *same* trace and the output traces
diverge — even though the trace itself is deterministic. The design pins this down three
ways: (a) the trace is a **step function held between edges** (§1c), so a read is
value-stable except across an actual listed edge — a replay only has a window to race in
if an input edge is scheduled at the exact contested tick; (b) **reactive rebase `now <-
tb`** (§7) collapses the two clocks to one across every `WAITPIN`, which is precisely
where reactive reads happen, so `now == tb` at the sample and the window closes; and (c)
A6's **fixed synchronizer latency** (§10) turns any residual offset into a *constant,
modeled* number of ticks that the emulator applies identically (sample at `now + Lsync`),
making the two reads land on the same logical instant by construction. The honest
statement B9 publishes: replay is bit-exact under the full-drain sync rule plus rebase
plus fixed `Lsync`; a trace that places an input edge *inside* an unrebased sampling
window is the one case the tool must reject (or snap the edge to a tick boundary), and
the record step enforces this by only emitting edges on integer `tb` ticks.

## 5. Done when

A `replay` tool reads `<session>.fw` + `<session>.trace`, runs both engines, and the
assertion `rtl = gold` holds — i.e. the captured session reproduces **bit-for-bit** in
the emulator and the RTL. Concrete acceptance experiment (uses the stimulus already in
the tree): take the `reactive` program `[| set p0 d10 High; waitpin p8 l1; set p0 d10
Low |]` with master `fun pin t -> if pin = 8 then t >= 15 else true`
(`test/execsim/execsim.ml:131-133`); (1) **record** by sampling that master over
`t = 0..40` into a `.trace` — it yields exactly one edge line, `15 8 1`, with `idle 1`;
(2) **replay** `input_of_trace` of that file through `Emu.run ~input` and
`run_rtl_react ~input`; (3) assert both emit the same two absolute-time events
`(10, 0, 1)` and `(25, 0, 0)` — the post-`WAITPIN` `SET` rebased to fire at `now == tb ==
25`. Bit-identical on both engines ⇒ B9 satisfied. Extend to the `recognize` SPI-slave
session (`test/execsim/execsim.ml:136-148`) as a second fixture to exercise `BRPIN` +
multi-edge input.
