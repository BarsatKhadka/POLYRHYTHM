# A3 -- Input appointments (design note)

Status: DESIGN (RTL pending, next ISA-v2 piece after A2). Pairs with **A4**
(receive path to host). This note is the plan the RTL will follow, the same way
`docs/atomic_multipin.md` de-risked A2 before implementation.

## 1. Problem

Today the only way firmware reads a pin is `WAITPIN` (stall until a level) and
`BRPIN` (branch on the current level) -- both read the *present* level at the
sequencer's current time. Real recognizers need two things the present-level read
cannot express:

* **Timed sample** -- "at fire-time *t*, capture pins[mask]". UART RX samples at
  each bit *centre*; a 1-Wire read slot samples at a fixed offset after the master
  pulls low; SPI-target latches data on the clock edge. The sample instant is a
  *scheduled appointment*, not "now".
* **Edge timestamp** -- "record the time of the next rising/falling edge on pin
  *p*". IR-NEC, DHT22, SENT, HX711-DOUT and every pulse-width/period protocol are
  decoded from *durations* = differences of edge times. Today those are recovered
  only in the external oracle; A3 makes the chip itself measure them.

Both must flow through the **same time-ordered PIFO** as the output appointments
-- that is the architectural point: one queue schedules drives *and* samples, so a
mixed program (drive SCLK, sample MISO, drive again) is one ordered stream.

A3 closes the loop from "emit any protocol" to "recognise any protocol with no
protocol-specific logic": the done-bar is UART RX, 1-Wire read slots and IR-NEC
decode built from these primitives alone.

## 2. Two appointment kinds, one queue

An appointment today is the A2 wide payload `(fire_time, mask[16], values[16],
mode[2])`. A3 adds a **kind** so the fire path knows to drive vs sample:

```
kind = OUTPUT (00) : A2 masked write  -- drive mask to values with mode (today)
kind = SAMPLE (01) : at fire_time, capture pin_in[mask] -> RX FIFO (tagged SAMPLE)
kind = TSTAMP (10) : arm an edge watch on the single pin in `mask`; mode[0] picks
                     the edge (0=falling,1=rising). On that edge, latch the time
                     base tb -> RX FIFO (tagged TSTAMP). Fires once, then disarms.
```

* **SAMPLE** is a normal time-keyed entry: it sits in the PIFO at its `fire_time`
  and, when popped by the existing `fire` (due/overdue) logic, the fire path reads
  `pin_in & mask` instead of writing `pins`. Zero change to the ordering network.
* **TSTAMP** is event-driven, so it does *not* live in the PIFO. It arms a small
  **edge-capture unit** (a watched-pin index + edge select + a 1-bit armed flag +
  the registered previous level). When the selected edge is seen, it writes `tb`
  to the RX FIFO and clears armed. The scheduling verb only *arms* it; the queue
  stays purely time-ordered. (A later revision could allow N capture units for N
  concurrently-watched pins; v1 ships one, which already does IR-NEC: re-arm after
  each edge in firmware, reading the running timestamps out of the FIFO.)

Rationale for keeping TSTAMP out of the PIFO: a priority queue keyed on time
cannot order an event whose time is unknown until it happens. A dedicated armed
comparator is the honest, small structure; it is the input dual of the time base
(which is itself just a free-running comparator against the head key).

## 3. ISA encoding

Reuse the `SETM` family rather than burn new opcodes: `SETM` already carries a
mask (operand) + mode (flags[1:0]). Add a 2-bit **kind** in the currently-reserved
`flags[5:4]` of the `SETM` word (`b_kind`):

| Field | Bits | Contents |
|-------|------|----------|
| `op` | [31:28] | `0111` (SETM family) |
| `flags[1:0]` | [17:16] | mode / edge-select (TSTAMP: bit0 = rising) |
| `flags[5:4]` | [21:20] | **kind**: 00 OUTPUT, 01 SAMPLE, 10 TSTAMP |
| `operand` | [15:0] | pin mask (SAMPLE) / one-hot watched pin (TSTAMP) / mask (OUTPUT) |

So `OUTPUT` is exactly today's `SETM` (kind defaults 00 -> zero change to A2
firmware/tests). New builders in `lib/isa/isa.ml`:

```
sample ~mask ()                   (* kind=01: WAIT the accumulator's delay, then capture pins[mask] *)
tstamp ~pin ~edge:Rising ()       (* kind=10: timestamp next edge on pin *)
```

**SAMPLE carries its delay in the accumulator.** A sample has no values to stage,
so the accumulator (the `LOAD` target) is free -- SAMPLE reuses it as a *delay*:
`load delay; sample ~mask` advances `now` by `delay` and then captures at the new
time. Repeating walks the cursor forward -- UART RX is `load (1.5 bits); sample`
then `load (1 bit); sample` x7; a 1-Wire read slot is `load (slot offset); sample`.
This is the one clean non-driving time advance the ISA needed (today only SET/SHIFT
advance time, and they drive a pin). TSTAMP does not advance `now`: it arms the
capture unit and the sequencer continues; the edge is latched asynchronously.
(Implemented and validated on the emulator in `test/a3emu`: UART byte 0xB4 and a
1-Wire read bit recovered from appointments alone.)

## 4. Datapath

* **Sequencer** (`lib/seq/seq.ml`): the `SETM` branch gains `q_kind <- flags[5:4]`
  and keeps raising `q_write`/`q_mask`. SAMPLE enters the PIFO as a wide entry with
  `kind=01`; TSTAMP does *not* `q_write` -- instead it raises `q_arm` + `q_watch`
  (one-hot pin) + `q_edge`, consumed by the capture unit.
* **PIFO** (`rtl/pifo.ml`): payload widens by the 2-bit `kind` (34 -> 36 bits).
  Ordering/compare/free logic unchanged (same as A2's widening).
* **Fire path** (`src/pe_soc.v`): on `fire`, branch on `head_kind` --
  `OUTPUT` -> the A2 masked write (unchanged); `SAMPLE` -> push
  `(tag=SAMPLE, pin_in & head_mask)` into the RX FIFO. The `late` logic is shared.
* **Edge-capture unit** (`src/pe_soc.v`, new): `armed`, `watch_idx`, `edge_sel`,
  `prev_lvl`. Each cycle, if `armed` and the selected edge on `pin_in[watch_idx]`
  is seen (`prev_lvl != cur` with the right direction), push `(tag=TSTAMP, tb)`
  into the RX FIFO and clear `armed`.
* **Input synchronization (A6 dependency):** `pin_in` must be two-flop
  synchronized before both the SAMPLE read and the edge detector, and the sync
  latency becomes a documented constant the certifier accounts for. A3 lands with
  the synchronizers (folds A6 in) so sampled/timestamped values are metastability-
  safe; the constant is added to the ISA notes.

## 5. Receive path to host (A4)

A3 produces into an **RX FIFO**; A4 exposes it to the host:

* FIFO: 16 entries x 18 bits `(tag[1:0], data[15:0])` (`data` = sampled pins or a
  16-bit truncation of `tb` for timestamps; a wider timestamp is a later option).
  A sticky `rx_overflow` flag when a push hits a full FIFO (the input dual of
  `late`).
* Host readback: the current host port is **write-only** (no MISO). A4 adds a
  read mode -- while `run=1` and the host asserts a read strobe, the FIFO head is
  shifted out LSB/MSB on a chosen output pin (candidate: `uo_out[7]` repurposed as
  MISO in read mode, or a `uio` pin with its `oe` driven), advancing the FIFO per
  word. Exact pin is an interface decision recorded in the pinout (C10); it must
  not collide with a protocol output in the demo mapping. The whole-chip testbench
  reads back the captured bytes and checks them against the stimulus.

## 6. Why this is the clean recognizer

* **UART RX:** `tstamp` the falling start edge, then schedule `sample` at start +
  1.5 bits, +2.5, ... -> the data bits land in the RX FIFO; no UART-specific state
  machine, just appointments.
* **1-Wire read slot:** drive low briefly (OUTPUT), release (HiZ, A2), `sample`
  at the read instant -> the presence/bit value is captured.
* **IR-NEC:** `tstamp` successive edges; the firmware reads the timestamps and the
  differences are the mark/space durations -> symbols, all on-chip.

The same queue that made "timing is data" work for *output* now does it for
*input*: a recogniser is just a program of sample/timestamp appointments.

## 7. Verification plan (mirrors A2)

* Emulator (`lib/emu/emu.ml`): SAMPLE reads the supplied `input` stimulus at
  `now` and records it; TSTAMP scans the stimulus for the next edge and records
  its time -- the golden model for the differential.
* Differential: extend `test/execsim` (already drives `pin_in` reactively) to a
  lockstep on the RX stream (RTL FIFO contents == emulator captures) over random
  stimulus; add SAMPLE/TSTAMP to the fuzzer generator.
* SoC testbench (`rtl/pe_soc_a3_tb.v`): drive a UART byte / a 1-Wire slot / an
  IR-NEC burst on `ui_in`, run a recogniser program, read the RX FIFO back through
  the A4 host read path, assert the recovered bytes/durations.
* Formal (z3): the edge-capture unit records the *first* matching edge after arm
  and exactly once (no double-count, no miss within one cycle of resolution); the
  SAMPLE read at `fire_time` equals the synchronized `pin_in` at that tb.
* Coverage: new bins for kind=SAMPLE/TSTAMP, FIFO full (overflow), both edges.

## 8. Honest scope / risks

* One edge-capture unit in v1 -> only one pin timestamped at a time; concurrent
  multi-pin timestamping waits on either N units or hardware threads (A8). IR-NEC
  (single IR line) is fine; two simultaneous single-wire buses are not, and that
  limit is stated.
* The 16-bit timestamp truncation wraps at 2^16 ticks; durations longer than that
  need the full 32-bit tb exposed (cheap extension, flagged).
* A4's readback pin is a genuine interface change (no MISO today); it must be
  chosen so it does not shadow a protocol output in the demo pinout.
* Metastability on `pin_in` is handled by folding in the A6 synchronizers; without
  them a sampled value could be ambiguous at an edge -- so A3 does not ship without
  them.

## 9. A4 serial read-back, overflow surfacing, and H1 checksum (IMPLEMENTED)

Section 5 above is the plan; this section records what actually shipped in
`src/pe_soc.v`. All of it reuses existing `ui_in` control bits -- no new top-level
ports (the TT pinout stays 8/8/8). Everything here is live only while `run=1`.

### 9.1 Read-back control-bit map (run mode)

| `ui_in[4]` | `ui_in[7]` | Mode | Output |
|:---:|:---:|------|--------|
| 1 | 0 | **Parallel** RX head (unchanged A4) | `{uio_out, uo_out}=rx_head[15:0]` on the pins |
| 1 | 1 | **A13 status word** (unchanged) | `uo_out = {q_hiwater[4:0], contention, rx_overflow, late}` |
| 0 | 1 | **Serial read-back** (new) | `uo_out[7]`=MISO, `uo_out[6]`=rx_overflow |
| 0 | 0 | normal protocol drive | `pins` |

The serial domain is `run & ui_in[7] & ~ui_in[4]`, which is orthogonal to both the
parallel port (`ui_in[4]=1`) and the status word (needs `ui_in[4]=1`), so no
existing read mode changes. `ui_in[7]=1 & ui_in[4]=0` was previously an unused
combination.

### 9.2 Serial read-back protocol (few-wire host)

A host with only a couple of free wires streams a 16-bit word out of a single
**MISO** pin, `uo_out[7]`:

* **Pins:** `ui_in[7]`=1 (enter serial domain), `ui_in[4]`=0; `ui_in[6]` =
  **source select** (0 = RX FIFO head `data[15:0]`, 1 = program checksum);
  `ui_in[0]` = **serial shift clock** (reuses the loader's synchronised `sck_rise`,
  which is idle in run mode); `ui_in[5]` = **latch/advance** strobe.
* **Sequence:** pulse `ui_in[5]` (rising edge) to latch the selected 16-bit word
  into the shift register. For an RX read this *also* pops the FIFO so the next
  latch returns the next entry; for a checksum read nothing is popped. Then read
  `uo_out[7]`, and for each subsequent bit drive one rising edge on `ui_in[0]`.
* **Bit order:** **MSB first** -- bit 15 is presented at latch time, then the
  register shifts left on each `sck_rise`, so 16 reads recover `[15:0]`.
* Both the serial clock (`ui_in[0]`) and the latch strobe (`ui_in[5]`) pass through
  the existing two-flop input synchroniser + edge detector, so the host holds each
  level for a few cycles exactly as it does for the SPI load.

The host-side driver is `host/pe_host.py` (`read_rx_serial`, `read_checksum`); the
whole-chip test is `rtl/pe_soc_a3_tb.v` (`serial_read16`), which shifts a captured
RX word out bit-for-bit and asserts an exact match.

### 9.3 `rx_overflow` surfacing

The sticky `rx_overflow` flag (set when a SAMPLE/TSTAMP push hits a full 16-entry
FIFO) is now observable to the host two ways, without consuming the FIFO:

* in the **A13 status word** on `uo_out[1]` (`ui_in[4]=1 & ui_in[7]=1`), and
* on a **dedicated pin `uo_out[6]`** whenever the serial domain is selected, so the
  few-wire serial host sees overflow alongside MISO on one read.

`rx_overflow` is cleared by `seq_clear` (reset or `run=0`), i.e. a fresh run starts
clean. The A3 testbench overflows the FIFO with a 20-sample program and checks the
flag on both surfaces.

### 9.4 H1 program checksum ("verify by checksum read-back")

`src/pe_soc.v` keeps a running **XOR** of every 32-bit word the host writes during
load: `prog_xor <= prog_xor ^ sh` on each accepted write (`run=0`). It is folded to
16 bits for read-back as `csum16 = prog_xor[15:0] ^ prog_xor[31:16]`. `reset` clears
it, so a reprogram-after-deselect (the host drops `rst_n` to rezero `load_addr`)
also rezeros the checksum and the new program's checksum starts fresh.

After load the host reads `csum16` back over the serial port (`ui_in[6]=1`) and
compares it to the XOR-fold it computed locally over the words it sent
(`PeHost.program_checksum`). A mismatch means the program memory is not what was
intended -- the load is rejected before `run`. `host/scenario.py` does exactly this
for two different firmwares, and `rtl/pe_soc_a3_tb.v` asserts the read-back equals
the checksum computed over the known program.
