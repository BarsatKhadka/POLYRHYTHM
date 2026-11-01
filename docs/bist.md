# B6 — Built-in self-test of any protocol (design note)

Status: DESIGN landed; RTL + experiment deferred to the ISA-v2 / thread batch.
Depends on: A8 hardware threads (emitter + recognizer concurrent), B2 the
provably-inverse emit/recognize pair (`formal/inverse_symbolic.py`), A4 the RX
FIFO to host, A13 telemetry (the sticky `late` flag + status registers), the host
port (`docs/host-port.md`).
Done-when experiment: `test/bist` (described in §7).

## 1. Problem and the idea

A fixed-function peripheral can only be tested by wiring it to real external
hardware and watching the bus. PE-Chip can test **itself**: it already compiles
one protocol description into an **emitter** firmware and a **recognizer**
firmware that are **provably inverse** (B2 — `decode(emit(x)) = x`, proven
symbolically in `formal/inverse_symbolic.py`, exhaustively over 69,136 payloads).
So at boot, run both at once:

```
   emitter thread ──drives──► [loopback] ──► recognizer thread
                                                    │
                                              recovered value
                                                    │
                                        compare == known test value ?
                                                    │
                                    pass/fail + fault code ──► host port
```

If the chip's datapath, PIFO, time base, transform socket and pin unit all work,
the recognizer recovers exactly what the emitter sent. A single point of
corruption anywhere in that loop breaks the round-trip and is reported. This is a
**power-on confidence check for the whole timed-I/O path**, using no external
instrument and no hand-written checker — the recognizer *is* the compiled inverse
of the emitter, so BIST inherits B2's correctness oracle for free.

## 2. Loopback wiring — internal and external

The 8 **bidirectional `uio` pins** are the protocol port (`docs/architecture.md`
§9; only `uio` can tri-state and turn around), so they are what BIST loops. Two
modes:

**(a) Internal loopback (default, every boot, no board support).** A config bit
adds a **loopback mux** in the pin unit that routes a selected `uio_out` bit back
into the `pin_in` path the recognizer samples, *inside the chip*:

```
                 ┌─────────────── cfg.bist_loopback = 1 ───────────────┐
   emitter ──►  uio_out[k] ──┬──► (pad, ignored in internal mode)      │
                             └──────────────────────────────────────►  pin_in[k] ──► recognizer
```

In `src/pe_soc.v` today the sequencer reads `pin_in = {uio_in, ui_in}`
(`src/pe_soc.v:62`) straight from the pads. Internal loopback inserts a mux:
`pin_in[k] = bist_loopback ? pins[k] : uio_in[k]`, selecting the chip's own
driven value. This tests the **full digital datapath** (schedule → PIFO → time
base → drive → sample → recognize) with the pads excluded, which is correct for a
boot check: it must not depend on anything off-chip being wired.

**(b) External loopback (optional, thorough).** With a loopback jumper on the
Pmod (one `uio_out` wired to one `ui_in`/`uio_in`), BIST additionally exercises
the **pads and board** — the path B5 calibrates. Same firmware; only
`cfg.bist_loopback = 0` and the physical jumper differ. This is the H6 silicon
bring-up step after internal BIST passes.

Pin pairing is a config register (`bist_src_pin`, `bist_dst_pin`) so a protocol
needing N pins (SPI: SCLK + MOSI + MISO-loop) maps each driven pin to the input
the recognizer reads.

## 3. The BIST sequence (per protocol)

BIST runs as **two hardware threads (A8)** issuing into the one shared PIFO, each
with a pin-ownership mask (B4):

| thread | role | owns |
|---|---|---|
| T0 | **emitter** — emit firmware for protocol P with a fixed test payload | the driven pin(s) |
| T1 | **recognizer** — the compiled B2 inverse of P's emitter, reads the loopback | the sampled pin(s) |

Sequence for one protocol:

1. Host (or a boot ROM stub) loads emitter into T0, recognizer into T1, sets
   `cfg.bist_loopback`, the pin pairing, and protocol config (transform select,
   shift dir, bit rate).
2. **Emit a known value.** T0 emits a fixed self-test pattern — recommend a value
   that exercises every transform and both edges, e.g. `0xA5`/`0x5A` alternating
   plus an all-ones and all-zeros frame (the existing UART `0x55` load→run test is
   the template, `rtl/pe_soc_tb.v`).
3. **Recognize it.** T1, running concurrently, samples the looped-back pin and
   reconstructs the value through the inverse transform chain.
4. **Compare.** The recovered value is checked against the known value. Two
   equivalent realizations:
   * *in-firmware*: T1 loads the expected value into the **compare register** and
     branches on the `match` pseudo-pin (`docs/architecture.md` §3) — a mismatch
     sets the fault;
   * *host-side*: T1 writes the recovered bytes into the **RX FIFO (A4)** the host
     reads back (`docs/host-port.md`, capture FIFO path `0x203`), and the host
     compares. Recommended default is in-firmware compare (no host round-trip at
     boot) with the recovered bytes *also* available in the RX FIFO for
     diagnosis.
5. Advance to the next protocol; accumulate results.

Because B2 guarantees `decode(emit(x)) = x`, step 4 needs **no hand-written
expected waveform** — the pass condition is simply "recovered == emitted," and the
test payload is the only thing BIST must know.

## 4. Pass/fail and fault code to the host (A13 telemetry)

Results surface over the host port as a **BIST status block** in config/status
space (`docs/host-port.md` address map, alongside `0x201` status):

| address | field | contents |
|---|---|---|
| `0x201` | status | adds a `bist_done` bit and a `bist_pass` (all-protocols) bit |
| `0x208` | `bist_result` bitmap | one pass/fail bit per protocol tested (bit i = protocol i passed) |
| `0x209` | `bist_fault` code | details of the **first** failing protocol |

The `bist_fault` code is structured so a failure is diagnosable, not just a red
light (STANDARD.md §9 "a useful rejection beats an unexplained malfunction"):

```
bist_fault:
  [15:12]  protocol id      which protocol failed first
  [11: 8]  stage            1=no edges seen  2=framing/sync lost
                            3=value mismatch  4=late (timing)  5=overflow
  [ 7: 0]  detail           mismatching bit index, or recovered-vs-expected xor
```

It folds in the **existing sticky telemetry flags**: the `late` flag
(`src/pe_soc.v:91,108`) raised during a BIST run becomes `stage = 4` (the
datapath works but missed timing — a clock/margin fault), and the A5
`overflow`/A2 `conflict` flags map to `stage = 5`. So BIST reuses the telemetry
A13 already defines rather than inventing a parallel reporting path; a BIST
failure is one read of `0x208`/`0x209`.

## 5. What a "fault" is, and how BIST catches it

In simulation a fault is an **injected corruption** forced into the loop; BIST
must turn each into a `bist_result` fail bit with a matching `bist_fault` stage:

| injected fault (sim `force` / mutation) | what breaks | detected as |
|---|---|---|
| **stuck-at** on a loopback pin (force `pin_in[k]` to 0 or 1) | recognizer sees a frozen line | stage 1 (no edges) or 2 (sync lost) |
| **single-bit flip** in the emitted stream | one symbol wrong | stage 3 (value mismatch), detail = bit index |
| **delay injected** so an edge fires late (e.g. a forced PIFO stall) | round-trip timing slips | stage 4 (`late` flag) |
| **mutated transform config** (wrong CRC poly / NRZI off) | encode ≠ decode inverse | stage 3 mismatch |
| **mis-paired loopback** (wrong `bist_dst_pin`) | recognizer reads the wrong wire | stage 1 |

Each is a concrete testbench action; the done-when (§7) requires at least one
injected fault to be caught with the correct stage. This also ties BIST to
**mutation testing (E16)**: a mutant that survives the oracle but is caught by
BIST — or vice versa — is a reportable coverage finding.

## 6. Which protocols BIST covers first

Order by "has a proven B2 inverse pair" and "simplest loopback":

1. **UART** — one pin, asynchronous, baud known at boot; the simplest round-trip
   and already the whole-chip smoke test (`0x55`, `rtl/pe_soc_tb.v`). First.
2. **SPI** — self-clocked, 2–4 pins; loop SCLK+MOSI out and sample them back,
   exercises the sampled-input path (A3) and multi-pin.
3. **I2C** — open-drain + the `match` pseudo-pin; needs the pull-up / open-drain
   electrical model (E14), so it comes after the push-pull pair works.
4. **Manchester / PS/2** — have independent recognizers already; exercise the line
   coder and edge-timestamp recovery.
5. A fifth from the breadth set (e.g. CAN with bit-stuffing, which stresses the
   stuff/destuff transform) to meet the "≥5 protocols" bar.

UART/SPI/I2C are the C1–C3 floor and all three have B2 inverse pairs, so they are
the natural first three; two more reach the done-when count.

## 7. Done when — the experiment (`test/bist`)

> **BIST runs for ≥5 protocols at boot through loopback and catches an injected
> fault**, reported over the host port.

Exact procedure, wired into CI as `test/bist`:

1. **Boot BIST, internal loopback.** For each of the 5 protocols (§6): load the
   emitter (T0) + recognizer (T1), set `cfg.bist_loopback = 1` and the pin
   pairing, run the §3 sequence in the whole-chip testbench, and read `0x208`.
   **Assert all 5 `bist_result` bits = pass** on the good design (round-trip
   recovers the known payload for every protocol).
2. **Fault injection (one per fault class in §5).** Re-run with a forced
   corruption — e.g. `force` a stuck-at on the loopback pin for protocol P, or a
   single-bit flip in T0's emitted stream, or a forced late event. **Assert
   protocol P's `bist_result` bit = fail, `bist_pass` = 0, and `bist_fault`
   carries the matching `stage`** (stuck-at → stage 1/2; bit-flip → stage 3 with
   the right bit index; forced-late → stage 4). The other four protocols must
   still pass (the fault is localized, not a blanket failure).
3. **Host read-back.** The host (cocotb SPI driver, `test/test.py` style) reads
   `0x201`/`0x208`/`0x209` over the real host port and the test asserts the host
   sees the same pass bitmap and fault code — proving the result reaches the
   outside world, not just an internal register.
4. **External-loopback smoke (optional, H6).** With `cfg.bist_loopback = 0` and a
   modeled Pmod jumper, confirm at least UART passes through the pad path too.

The test passes iff step 1 is all-pass, step 2 produces the correct localized
fail + stage for each injected fault class, and step 3 confirms host visibility.
This is also the first row of the H6 silicon bring-up plan — "reset, loader,
BIST, then each protocol."

## 8. Ties to the rest of the stack

* **A8 (threads):** emitter and recognizer are two concurrent contexts sharing
  the one PIFO; BIST is therefore *also* a minimal A8 concurrency demo and
  exercises the B4 pin-ownership / isolation machinery (T0 and T1 must not
  corrupt each other's timing).
* **B2 (inverse pair):** BIST has no hand-written checker — the recognizer is the
  proven inverse of the emitter, so "recovered == emitted" inherits B2's oracle.
  Conversely, BIST passing on real RTL is end-to-end evidence for B2's claim
  through the whole chip, not just the symbolic model.
* **A13 (telemetry):** reuses the sticky `late`/`overflow`/`conflict` flags and
  the status register path; no new reporting mechanism.
* **B5 (pad skew):** shares the loopback hardware — the §7(4) external-loopback
  path is exactly the measurement path B5's calibration routine (a) uses
  (`docs/pad_skew_calibration.md` §7).
