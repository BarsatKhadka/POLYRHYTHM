# A2 -- Atomic multi-pin appointments (design note)

Status: DESIGN + PROOF + **RTL landed** (ISA-v2 batch, A2 ✅).
Formal model: `formal/atomic_multipin_z3.py` (run `python3 formal/atomic_multipin_z3.py`).

RTL as built (matches this note, with one placement choice): the legacy->wide
expansion is done in `src/pe_soc.v` at the PIFO insert (a plain SET/SHIFT becomes
the one-hot-mask special case `mask = 1<<pin`), not in the sequencer decode, so
the existing differential fuzzer/execsim keep driving the unchanged narrow
sequencer ports while the PIFO still stores a single wide payload and there is one
fire path. `SETM` is opcode 7 (`lib/isa/isa.ml`), the sequencer raises a
`q_is_setm`/`q_mask`/`q_mode` side-band (`lib/seq/seq.ml`), the PIFO payload widens
to `(mask[16], values[16], mode[2])` (`rtl/pifo.ml`, 34 bits/entry), and the fire
path is the masked write below plus a reset-FF `uio_oe_r`. Verification: the SoC
testbench `rtl/pe_soc_setm_tb.v` proves atomic drive (`uo[3:0]` steps 0x0->0xA in
one edge), HiZ release (`uio_oe` 0xFF->0xFE) and later-wins (overlap pin takes the
later SETM's value -> 0x9); the z3 model proves the algebra; the updated 20k-op
`formal/pifo_diff_tb.v` and `pifo_mutation.sh` (4/4 killed) cover the widened queue.

## 1. Problem

Today an appointment is `(fire_time, pin, value)` -- exactly one pin moves per
fired appointment. In `src/pe_soc.v` the fire path is a single-bit write:

```verilog
// src/pe_soc.v, run-mode clocked block
if (fire) begin
  pins[head_pin] <= head_val[0];     // ONE pin per appointment
  if (tb > head_key) late <= 1'b1;
end
```

Many protocols need **several pins to change on the exact same cycle**:

* **SPI** -- SCLK and MOSI (and sometimes CS) must settle together; a one-cycle
  skew between clock and data is a protocol violation, not just jitter.
* **Parallel / memory buses** -- an N-bit data word plus a strobe present as one
  atomic transfer; the receiver latches on the strobe edge and must see all data
  bits already valid.
* **Stepper / BLDC phases** -- the phase pattern (A, A', B, B') steps as a unit;
  a transient half-stepped pattern can cock the rotor or short a half-bridge.

The current firmware works around this with the `chain` flag (`flags[3]`,
`q_chain`): emit one `SET` per pin, each marked "group with the next". But each
chained `SET` is still a **separate appointment** inserted into the PIFO and
fired on its **own cycle**. The pins therefore walk to their targets one cycle
apart -- there is an observable intermediate state where some pins have moved and
others have not. That is exactly the hazard SPI/bus/stepper cannot tolerate.
`chain` reduces *scheduling* skew but does not give *atomicity*.

A2 makes the atomicity real: one appointment carries a **pin mask** plus
**per-pin values** and a **drive mode**, and the pin driver applies all of them
in a single clocked assignment.

## 2. New appointment shape

```
old:  (fire_time[15:0], pin[3:0],  value[1:0])
A2 :  (fire_time[15:0], pin_mask[15:0], values[15:0], drive_mode[1:0])
```

* `pin_mask[15:0]` -- one bit per drivable pin. `pins` is 16 wide
  (`uo_out = pins[7:0]`, `uio_out = pins[15:8]`), so the mask is 16 bits.
* `values[15:0]`   -- the target logic level for every masked pin (bit i is the
  level pin i is driven to; bits outside the mask are don't-care).
* `drive_mode[1:0]` -- how the output-enable (`uio_oe`) is handled for the masked
  **bidirectional** pins:
  * `00 = DRIVE` -- masked pins are actively driven to `values`; for the uio half
    the corresponding `uio_oe` bits are **set**.
  * `10 = HIZ`   -- masked pins are released; `uio_oe` for the masked uio bits is
    **cleared** and `values` is ignored. This is how a shared bus (I2C, 1-Wire,
    SPI with multiple followers) is let go.
  * `01`, `11`   -- reserved (decode as DRIVE for now).

  The `00/10` codes deliberately reuse the existing `SET` drive-level convention
  (`Low=00`, `High=01`, `HiZ=10` in `flags[1:0]`, see `docs/isa_reference.md`), so
  the HiZ code point keeps its meaning.

## 3. ISA encoding -- the `SETM` verb

The frozen word layout (`docs/isa_reference.md`) is:

| Field | Bit range | Width |
|-------|-----------|-------|
| `op` | [31:28] | 4 |
| `pin` | [27:24] | 4 |
| `flags` | [23:16] | 8 |
| `operand` | [15:0] | 16 |

A 16-bit mask **and** 16 value bits do not both fit beside a 4-bit opcode in one
32-bit word. We therefore stage the values in the existing 32-bit accumulator
(the `shifter` datapath that `LOAD` already writes) and spend the `SETM` word on
the mask + mode:

```
LOAD  values16          ; acc[15:0] <- per-pin target levels
SETM  pin_mask, mode     ; fire an atomic masked write using acc as the values
```

`SETM` word (new opcode `op = 0111 = 7`; current ISA uses 0..6):

| Field | Bits | Contents |
|-------|------|----------|
| `op` | [31:28] | `0111` (SETM) |
| `pin` | [27:24] | unused, 0 |
| `flags[1:0]` | [17:16] | `drive_mode` (00 DRIVE / 10 HIZ) |
| `flags[3]` | [19] | `chain` -- group with the next appointment (compat; see 6) |
| `flags[7:4,2]` | -- | reserved, 0 |
| `operand` | [15:0] | `pin_mask[15:0]` |

Example -- SPI drive SCLK (pin 0) high and MOSI (pin 1) low on the same cycle:

```
LOAD  0x0001            ; values: pin0=1, pin1=0
SETM  0x0003, DRIVE     ; mask = pins {0,1}, both applied atomically
```

Scheduling: `SETM` schedules at the sequencer's current time cursor, i.e.
`ins_key = seq_now`, exactly like a zero-delay `SET`. Because the `operand`
field is spent on the mask, `SETM` has no in-word delay immediate; a non-zero
offset is produced the same way a chained follow-on `SET` gets one today --
by the time-advancing verbs that precede it. If an explicit per-appointment
delay is later wanted alongside the mask, add a two-word `SETMD` form
(`LOAD values; LOAD delay; SETMD mask,mode`) that also stages the delay in the
accumulator high half -- a strict superset, left for the ISA-v2 follow-on.

The `isaref` drift test (`test/isaref`) and `lib/isa/isa.ml` are the source of
truth; adding `SETM` means extending the `Isa` module and regenerating
`docs/isa_reference.md`, not hand-editing it.

## 4. Pin driver -- the masked write

The run-mode block replaces the single-bit assignment with one masked write that
touches every masked pin in the **same** clocked assignment (so no intermediate
state is ever latched):

```verilog
// A2 replacement for the single-pin fire path
if (fire) begin
  pins <= (pins & ~head_mask) | (head_values & head_mask);   // atomic masked write
  // output-enable for the bidirectional (uio) half, masked:
  if (head_mode == DRIVE) uio_oe_r <= uio_oe_r |  (head_mask[15:8]);
  else /* HIZ */          uio_oe_r <= uio_oe_r & ~(head_mask[15:8]);
  if (tb > head_key) late <= 1'b1;
end
```

Two invariants, both machine-checked in the proof:

* **masked pins take the new value:** `(pins_next & head_mask) == (head_values & head_mask)`
* **unmasked pins are untouched:** `(pins_next & ~head_mask) == (pins & ~head_mask)`

`uio_oe` stops being the constant `8'hFF` and becomes a reset-`FF` register
`uio_oe_r` updated by the same masked discipline on its own bits, so a `HIZ`
appointment can release part of a shared bus while the rest stays driven.

## 5. PIFO interaction

The PIFO is a priority queue keyed on `ins_key` (the fire time). A2 does **not**
touch the ordering structure, the key, or the compare network -- only the
**payload** carried alongside each key widens:

```
old payload:  ins_pin[3:0]  + ins_val[1:0]              =  6 bits/entry
A2  payload:  ins_mask[15:0] + ins_values[15:0] + mode[1:0]  = 34 bits/entry
```

`head_pin`/`head_val` become `head_mask`/`head_values`/`head_mode`. The queue
slot storage widens; the comparators, `insert`/`pop`, `head_valid`, `any_valid`,
`free_found` logic are unchanged (they only ever looked at the key and valid
bits).

**Unification / backward compatibility.** A plain single-pin `SET (pin, value)`
is just the mask special case `mask = (1 << pin)`, `values = (value << pin)`,
`mode = DRIVE`. The decode can expand every legacy `SET`/`SHIFT` into the wide
`(mask, values, mode)` form at insert time, so the PIFO stores **only** the A2
payload and there is a single fire path. Existing firmware keeps running
bit-for-bit; `chain` becomes a pure firmware convenience (or is retired).

## 6. Conflict resolution

Two appointments with the **same fire_time** whose masks **overlap** both want to
drive a shared pin on the same cycle. The stated, deterministic rule:

> **Later-issued wins, per overlapping pin.** For a pin in both masks, the value
> from the appointment inserted **later in program order** (higher SRAM address
> / later `insert`) is the one that lands. Non-overlapping pins take their sole
> writer's value.

This is realizable for free: the PIFO already breaks key ties in insertion order
(a stable priority queue), so at a common `fire_time` the later-inserted
appointment is popped/folded last, and a masked write applies its overlapping
bits on top. Equivalently, folding the same-time appointments in insertion order
with `pins = (pins & ~M_k) | (V_k & M_k)` leaves overlapping bits holding the
last writer, which has the closed form

```
result = upd(p, M1 | M2, (V1 & (M1 & ~M2)) | (V2 & M2))      // seq #2 issued later
```

The proof shows this ordered fold **equals a single closed-form masked write**,
so the outcome is a total, well-defined function of the inputs -- i.e.
deterministic -- and that the overlap bits equal the later writer's values. It
also shows (negative control) that **without** a tie-break the two orders
disagree on overlap bits, which is precisely why the rule is needed.

An alternative "flag the conflict" policy (raise a sticky `conflict` status bit,
like `late`, when overlapping same-time masks are detected, and still apply
later-wins) is compatible and recommended as a diagnostic; it does not change the
driven result, only surfaces the collision to the host.

## 7. What the formal model proves

`formal/atomic_multipin_z3.py` (z3) proves, for the 16-bit pin register:

* **(a) atomic correctness** -- after one masked write, every masked pin equals
  its `values` bit and every unmasked pin is unchanged, and splitting the single
  write into any two disjoint sub-masks applied in either order yields the
  identical final state (confluence => no order-sensitive intermediate; in
  hardware it is one clocked assignment, so no intermediate is ever observable).
* **(b) disjoint composition** -- two same-time appointments with disjoint masks
  compose to the union masked write regardless of application order.
* **(c) conflict determinism** -- with overlapping masks, the "later-issued wins"
  fold equals a single closed-form masked write (a total function of the inputs)
  and the overlap bits equal the later writer; a negative control shows the
  order-free version is genuinely non-deterministic on overlap.
* **drive_mode / uio_oe** -- the masked output-enable update sets `oe` on driven
  masked uio pins, clears it on released (HIZ) masked uio pins, and leaves all
  other `oe` bits unchanged, in one step.

Each property prints `PROVEN` / `COUNTEREXAMPLE`; the script exits non-zero if any
property fails or if the negative control fails to produce its expected
counterexample.
