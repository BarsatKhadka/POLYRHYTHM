# PE-Chip debugger and trace views (checklist D6)

Status: DESIGN (no code landed yet). This document specifies three trace views
over the existing emulator in `lib/emu/emu.ml` and the one worked example a
newcomer uses to catch a seeded timing bug. It names the exact functions and
fields each view reads, and the minimal code each view needs, so that
implementation is a small, mechanical follow-up rather than a redesign.

Roadmap item: **D6 (P1) Debugger and trace views** — "Single-step emulator,
appointment-queue view, VCD aligned to source lines. Now: VCD output exists.
Done when: a newcomer finds a seeded timing bug with it in a usability test."

## What already exists (the hooks we build on)

Everything below is a thin reader over structures that `Emu.run` already
produces; the heavy lifting (decode, timing, reactive control) is unchanged.

- `Emu.run ?input ?max_steps (prog : Isa.t array) : result` — the step loop
  (`emu.ml:57-114`). One `while` iteration = one instruction retired.
- `type result = { events; appts; final_pc; steps }` (`emu.ml:33-37`).
  - `events : event list` — the pin waveform. `type event = { t; pin; v }`
    (`emu.ml:25`), `v : lvl = L0 | L1 | Lz`. `t` is the **absolute** edge time.
  - `appts : (int * int * int) list` — the appointment stream the sequencer
    emits, one tuple per edge, in execution order: `(delta, pin, value)` where
    `delta = i.operand` is the *hold* until the next edge (`emu.ml:79,85`).
  - `final_pc`, `steps` — where it stopped and how many instructions ran.
- `type state = { pc; now; shifter; ca; cb; msb_first; width; events }`
  (`emu.ml:43-52`) — the live machine state the single-step view renders.
  `now` is the time base (time of the next edge); it advances **only** on
  SET/SHIFT (`emu.ml:80,89`), never on LOAD/SETC/BRNZ/BRPIN. That asymmetry is
  the decoupling we want the views to make visible.
- `Isa.to_string (t : Isa.t) : string` (`isa.ml:114-127`) — the disassembler,
  the same one that produced `docs/isa_reference.md`. Every view prints the
  current instruction through this so the trace matches the ISA manual exactly.
- `Emu.write_vcd path ~pins ~names events` (`emu.ml:129-154`) — the existing
  minimal VCD writer. View 3 extends it.

### Key invariant the views rely on

`events` and `appts` are **index-aligned and equal length**: every non-cfg
`SET` and every `SHIFT` both `emit` an event *and* push an appt, in the same
iteration; cfg-`SET` and all control verbs do neither. So element `k` of
`appts` (its `delta`) belongs to element `k` of `events` (its absolute `t`),
and `events.(k).t` is that appointment's fire-time. Joining the two lists by
position needs no new bookkeeping.

---

## View 1 — Single-step in the emulator

### What to show each step

One line per retired instruction, printed *before* state mutates so the user
sees the instruction and the state it acted on, then a compact delta of what
changed. Fields, all read straight from `state`:

- `step` — the `steps` counter (`emu.ml:62`).
- `pc` — `s.pc`, and the disassembly `Isa.to_string prog.(s.pc)`.
- `now` — the time base before the instruction runs.
- `shifter` — `s.shifter` in hex (the LOAD/SHIFT source).
- `c0 c1` — `s.ca`, `s.cb` (loop counters, for BRNZ convergence).
- `cfg` — `s.msb_first` and `s.width` (so cfg-SET effects are visible).
- `edge` — if this instruction emitted, the `(pin, v)` and the resulting
  `now' = now + delta`; otherwise `—`.

### Textual trace format

A fixed-width table. `now` is shown as `now→now'` on the two time-advancing
verbs so the hold is visible inline; control verbs show `now` once and a `·`
for the edge column to signal "time did not move".

```
step  pc  instruction        now   →now'  sh=   c0 c1  cfg        edge
----  --  -----------------  ----  -----  ----  -- --  ---------  -------------
   1   0  LOAD 85               0      ·   0055   0  0  lsb w8    —
   2   1  SETC c0, 7            0      ·   0055   7  0  lsb w8    —
   3   2  SET p0, 0             0   →434   0055   7  0  lsb w8    p0=0  @0
   4   3  SHIFT p0 [434]      434   →868   002A   7  0  lsb w8    p0=1  @434
   5   4  BRNZ c0, ->3        868      ·   002A   6  0  lsb w8    — (branch)
   6   3  SHIFT p0 [434]      868  →1302   0015   6  0  lsb w8    p0=0  @868
   ...
```

Read it as: steps 1-2 and 5 leave `now` frozen (`·`) — the program is doing
bookkeeping for free. Steps 3, 4, 6 each push `now` forward by one
`uart_period`. A newcomer counts the `SHIFT` rows to confirm the byte width and
reads the final `now'` to confirm total frame length.

### Minimal code

`run`'s loop is the only insertion point. Add one optional callback and call it
once per iteration; default is a no-op, so all existing callers are unchanged:

```ocaml
(* new optional arg on run *)
let run ?(input = default_input) ?(max_steps = 100_000)
        ?(on_step = fun _ -> ()) (prog : Isa.t array) = ...
  (* inside the while, right after `let i = prog.(s.pc) in`: *)
  on_step (s, i);   (* s is the live mutable state; i the decoded instr *)
```

A separate `lib/emu/trace.ml` (or a block in the demo) supplies an `on_step`
that formats the row above with `Isa.to_string` and reads `s.now/s.shifter/...`.
No change to `result`, no change to timing. ~40 lines for the formatter, 2 lines
in `run`.

---

## View 2 — Appointment-queue view (the decoupling view)

This is the view that most directly exposes the architecture's one idea:
**the program races ahead issuing appointments, and pins fire later, in
time order.** It reads `result.appts` and `result.events` together.

### What to render

A time-sorted table of appointments as they are **inserted** (program/issue
order) versus when they **fire** (`event.t`, already time-sorted because this
golden model fires synchronously). Each row:

```
 #   issued@step  fire_time  pin  value   hold(delta)
--- -----------  ---------  ---  -----   -----------
 0            3          0   p0    0           434     start bit
 1            4        434   p0    1           434     data b0
 2            6        868   p0    0           434     data b1
 ...
 8           14       3472   p0    1           434     stop bit
```

`fire_time` = `events.(k).t`; `hold` = the `delta` from `appts.(k)`;
`issued@step` = the `steps` value when it was pushed (captured by the same
`on_step` hook, or recomputed by replay). The gap between a dense run of
`issued@step` values and a slowly advancing `fire_time` is the decoupling made
numeric: on a looping program the issue column can jump by several steps per
fired edge (the BRNZ/SETC rows cost program steps but zero time).

### ASCII timeline

Below the table, render one lane per pin, one column per quantum (downsampled to
fit the terminal), from `Emu.level_at events ~idle:L1 ~pin ~t` sampled across
`0 .. Emu.last_time events`. Mark each appointment's `fire_time` with a caret so
inserts/pops line up with edges:

```
          0    434   868  1302  1736  2170  2604  3038  3472
          |     |     |     |     |     |     |     |     |
 p0 (tx) ‾‾‾\___/‾‾‾\_______/‾‾‾\___________ ... ___/‾‾‾‾‾‾
            ^0   ^1  ^2      ^4  ^5          ...    ^8
            start d0  d1                            stop
```

The carets are the appointment numbers from the table; a user sees the queue
"draining" left-to-right in fire-time order while the program that filled it ran
to completion long before (in the RTL this is literal — the sequencer pushes
into the 16-entry PIFO and moves on; the emulator's `appts` stream is exactly
what it pushes).

### Why this one best exposes the decoupling

Views 1 and 3 are anchored to program order (PC) or to the waveform. This view
puts issue-order and fire-order side by side in one table, so "the program
finished issuing at step N but the last pin does not move until fire_time T" is
a single glance, not an inference. It is also the view that generalizes to the
multi-thread / out-of-order PIFO story (A8, E2): once appointments from several
threads interleave, time-sorted-by-fire is the only sane way to read them, and
issue-order no longer matches fire-order at all.

### Minimal code

Pure function over the existing result: `List.combine result.events
result.appts` gives `(event, (delta,pin,value))` pairs; sort by `event.t` (a
no-op for the golden model but correct for any reordered stream); format. The
timeline reuses `Emu.level_at` and `Emu.last_time` unchanged. `issued@step`
needs the View-1 `on_step` hook (or a one-line counter captured during replay).
~50 lines, no emulator change beyond the shared hook.

---

## View 3 — VCD aligned with source lines

### Goal

Every edge in the VCD should link back to the firmware line that scheduled it,
so a newcomer can click a transition in GTKWave/PulseView and know *which
instruction* fired it.

### Mechanism — a parallel event→PC map

`run` already knows the PC at each `emit` (it is `s.pc` in the SET/SHIFT arms,
`emu.ml:78,84`). Capture it into a parallel list the same way `events`/`appts`
are built, so the three lists stay index-aligned:

```ocaml
(* alongside s.events and appts, in run: *)
let src_pcs = ref [] in
(* in the SET and SHIFT arms, next to each `emit`/`appts :=`: *)
src_pcs := s.pc :: !src_pcs;
(* return it: add `src_pcs : int list` to result (List.rev !src_pcs) *)
```

Then extend `write_vcd` to take `?src` (the `src_pcs` list) and `?prog`. For
each timestamp `t` it already walks (`emu.ml:140`), it emits:

1. an extra scalar/vector VCD variable `src_pc[15:0]` whose value at `#t` is the
   PC of the edge scheduled at that time (join `events` with `src_pcs` by
   position, index by `(t,pin)`); and
2. a `$comment` line carrying the human-readable disassembly, e.g.
   `$comment t=434 pin=0 pc=3 SHIFT p0 [434] $end`, from
   `Isa.to_string prog.(pc)`.

`src_pc` as a real VCD vector shows up as a waveform lane: the user reads the
decimal PC under any edge and opens `docs/isa_reference.md`-style disassembly at
that line. Tools that ignore `$comment` still get `src_pc`; tools that show
comments (GTKWave) get the full mnemonic. The default args keep the current
`write_vcd` callers (`test/emu/emu_demo.ml:149,156,166`) working unchanged.

### Minimal code

~3 lines in `run` (the `src_pcs` ref + one push in each of the SET/SHIFT arms +
one field on `result`), and ~15 lines in `write_vcd` for the extra var and the
comment lines. No new file required.

---

## Worked example — a seeded off-by-one timing bug

Start from the real `uart_tx` program in `test/emu/emu_demo.ml:91-97`, which
emits a correct 8-bit UART frame (start + 8 data bits + stop) at
`uart_period = 434`:

```ocaml
let uart_tx byte =
  [| load byte;
     setc ~counter:0 7;                          (* 1: 8 data bits = 1 + 7 *)
     set ~pin:tx ~delay:uart_period Low;         (* 2: start bit *)
     shift ~pin:tx ~delay:uart_period ();        (* 3: data-bit loop body *)
     brnz ~counter:0 ~target:3;                  (* 4: -> 3 *)
     set ~pin:tx ~delay:uart_period High |]      (* 5: stop bit *)
```

**The seeded bug:** change line 1 to `setc ~counter:0 6`. The loop body (line 3)
now runs `1 + 6 = 7` times instead of 8 — only **7 data bits** are shifted, and
the stop bit fires one bit-period early. This is the classic "timing is data"
fault: no code is syntactically wrong, the frame is simply one bit short and the
receiver mis-frames every subsequent byte. (A second variant: delete line 5 —
the "missing stop bit" — surfaces the same way, as a frame that never returns to
idle.)

How each view surfaces it:

1. **Single-step (View 1).** The newcomer counts `SHIFT p0` rows between the
   start-bit `SET` and the stop-bit `SET`: there are **7, not 8**. The `c0`
   column starts at 6 (the disassembly row reads `SETC c0, 6`), confirming the
   off-by-one at its source. The final `now'` on the stop bit is `434 * 9 =
   3906`, one `uart_period` short of the correct `434 * 10 = 4340`.

2. **Appointment-queue / timeline (View 2).** The table has **8 appointments
   (0..7), not 9**, and the stop edge's `fire_time` is `3472`, not `3906`. On
   the ASCII timeline the `tx` lane is visibly one bit-cell shorter than a known
   good frame, and the caret count under the lane is short by one. This is the
   fastest "something is missing" signal because it is a direct length
   comparison, and it is where the decoupling matters: the program *ran to
   completion* (final_pc reached the end) yet the waveform is short — the bug is
   in what was *issued*, not in control flow.

3. **VCD aligned (View 3).** Opening the VCD, the user clicks the early stop-bit
   rising edge; `src_pc` reads **5** and the `$comment` shows `SET p0, 1`. They
   see the stop bit fired after only 7 data edges (whose `src_pc` all read 3),
   and jump straight to the firmware. This is the view that converts "the frame
   is wrong" into "instruction 1's count is wrong" without reading OCaml.

**Which to trust for *this* bug:** View 2 flags it first (short frame, missing
caret), View 1 localizes the count, View 3 names the line in the waveform tool a
newcomer already has open. In a usability test we expect a newcomer to reach for
View 2, then confirm in View 1.

---

## Done when

Per ROADMAP D6: **a newcomer (no prior exposure to the RTL or the emulator
internals) finds this seeded bug using these views in a usability test**,
without being told where to look. Concretely:

- the three views are reachable from one command on any `Isa.t array` program
  (e.g. a `--trace`, `--appts`, `--vcd` flag on the demo/CLI);
- at least one timed usability run records the newcomer locating the off-by-one
  (view used, time-to-find, whether they needed a hint) in the D6 evidence
  entry; and
- the trace format is stable enough that a regression test can assert the row
  count and the final `now` for `uart_tx 0x55`, so the debugger itself cannot
  silently drift from the emulator (same discipline as `test/isaref` for the
  ISA manual).

## Summary — the three views

| View | Reads | Anchored to | Best at |
|------|-------|-------------|---------|
| 1. Single-step | `state` (pc, now, shifter, counters, cfg) + `Isa.to_string` | program order (PC) | localizing *which instruction*; seeing `now` frozen on control verbs |
| 2. Appointment queue + timeline | `result.events` ⋈ `result.appts` | fire-time order | **exposing the decoupling** (issue vs fire), spotting short/missing frames |
| 3. VCD aligned to source | extended `write_vcd` + event→PC map | the waveform | linking any edge back to the firmware line in a standard wave viewer |

**The view that best exposes the decoupling is View 2 (the appointment-queue +
timeline view):** it is the only one that places issue-order and fire-order side
by side, so "the program raced ahead and the pins fired later, in time order" is
read directly rather than inferred — and it is the view that scales to the
multi-thread, out-of-order PIFO story (A8/E2) where issue-order and fire-order
genuinely diverge.
