# B2 — whole-chip-RTL loopback emit + recognise

`test/loopback` already shows 10 protocols emit+recognise over a looped-back pin on
the **emulator** (`Emu.run_threads`, the A8 model). This lifts that to the **real
RTL** and the **gate netlist**: a single firmware runs on `src/pe_soc.v` (+ deps),
**emits** a protocol waveform on output pin `uo_out[0]`, and — in the **same run** —
**samples** the physically looped-back line `uio_in[0]` via the A3 `SAMPLE`
appointment path into the A4 RX FIFO. `recovered == emitted` is asserted.

## How it is a true whole-chip loopback

One sequencer, one program, one run. The single time-cursor walks a merged,
strictly-increasing schedule of emit edges (on the bit-period grid) and `SAMPLE`
appointments (at bit centres), so emission and recognition are concurrent on the
one integrated SoC (sequencer + widened PIFO + A3 SAMPLE + A4 RX FIFO). The
testbench `rtl/pe_soc_loopback_tb.v` provides the loopback wire
(`uio_in = {7'b0, uo_out[0]}`) and reads the captured bits back over the **A4
parallel port** (`ui_in[4]`=read-enable, `ui_in[5]`=advance) — a **black-box** read
over the real pins, so the *identical* testbench runs on RTL and on the flattened
gate netlist with no hierarchical probes.

Per sampled window `w` (bit centre = `w*P + P/2`):

```
SET  p0 = level, delay 0        ; edge at w*P              (now unchanged)
LOAD P/2 ; SAMPLE mask 0x100    ; capture pin8 at w*P+P/2  (now -> w*P + P/2)
SET  p1 = 0,     delay P/2      ; harmless advance         (now -> (w+1)*P)
```

No hand-written golden vectors or recognisers: the firmware is built from the
frozen ISA (`lib/isa`) by `gen.ml` and is **emulator-self-checked under the same
loopback** (`lib/emu`) before it is handed to the RTL.

## Protocols that round-trip

| protocol        | kind                                   | P  | payload | samples | RTL | netlist |
|-----------------|----------------------------------------|----|---------|---------|-----|---------|
| `uart_8n1`      | UART-8N1 async frame (start/stop), LSB | 40 | 0x53    | 8       | ✅  | ✅      |
| `clk_byte_msb`  | synchronous clocked byte, MSB-first    | 24 | 0xC3    | 8       | ✅  | ✅      |
| `clk_word12_lsb`| 12-bit clocked word, LSB-first         | 20 | 0xABC   | 12      | ✅  | ✅      |

(The 12-bit word is sized to the 64-word `prog_mem` and the 16-entry RX FIFO.)

## Honesty boundary

The gold bar is "exhaustively for ALL protocols on RTL+netlist". What is actually
delivered:

- **3 protocols on the real RTL** (`src/pe_soc.v` + sequencer + PIFO + prog_mem),
  `recovered == emitted`.
- **the same 3 protocols on the yosys GATE NETLIST** (synth `pe_soc` to sg13g2
  cells, iverilog the netlist + sanitized sg13g2 models + `test/ihp_udp_prims.v` +
  behavioural `prog_mem`), `recovered == emitted`. (The deliverable floor was ≥1 on
  the netlist; all 3 pass.)
- **10 protocols on the emulator model** (`test/loopback/loopback_test.ml`),
  exhaustive over each payload space where small, including the pulse-width /
  pulse-distance families (servo PWM, IR-NEC, DShot) that the 16-entry RX FIFO
  cannot oversample in RTL.

So the RTL+netlist loopback covers the clocked / async-framed families that the
A3 center-sampling + A4 RX-FIFO architecture supports. The pulse-timing families
are no longer model-only: the **servo-PWM** pulse-timing family is now closed on
the real RTL + gate netlist in the sibling test `test/pulse_loopback`, which emits a
pulse and recognises it from the looped-back pin via two A3 **TSTAMP** edge-timestamps
(rising/falling) read back over the same A4 port. IR-NEC and DShot remain model-only
on this real-RTL path.

## Run

```
cd /Users/barsat/PE-Chip
source local-flow/env.sh ; export PATH=_opam/bin:$PATH
bash test/loopback_rtl/run.sh
```

Builds + self-checks the firmwares, runs the 3 protocols on RTL, synthesises
`pe_soc`, and runs the 3 on the gate netlist. Expected: `6/6 runs PASS`. Nothing
under `src/ lib/ rtl/` is modified; all build artefacts go to `/tmp`.

Files: `gen.ml` (firmware generator + model self-check), `dune`, `run.sh`,
`*.hex` (generated firmwares), `manifest.txt` (generated), and the testbench
`rtl/pe_soc_loopback_tb.v`.
