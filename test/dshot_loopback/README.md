# B2 DShot (pulse-width-coded) whole-chip loopback — emit + recognise on real RTL + netlist

Closes B2's last pulse-timing gap: a **multi-bit pulse-WIDTH-coded** protocol (DShot)
recognised on the **real integrated SoC** via the A3 **TSTAMP** edge-timestamp path, on
both the generated RTL and the yosys **sg13g2 gate netlist** — previously DShot was
model-proven only.

## What it does
One firmware (generated from the frozen ISA, `lib/isa`) both **emits** a DShot frame on
`uo_out[0]` and, in the **same** whole-chip run, **recognises** it from the physically
looped-back line `uio_in[0]`. Each DShot bit is a high pulse whose width encodes the bit
(short = 0, long = 1). For every bit the recogniser arms a rising-edge TSTAMP, drives the
rising edge, `WAITPIN` high (so the single armed-edge-capture unit catches it and
disarms), arms a falling-edge TSTAMP, holds high for the bit's width, drives the falling
edge, `WAITPIN` low. Recovered bit = threshold(`t_fall − t_rise`). The testbench
`rtl/pe_soc_dshot_loopback_tb.v` wires `uo_out[0] → uio_in[0]` and reads the `2·NBITS`
timestamps back over the A4 parallel port (black box → identical TB on RTL and netlist),
reconstructs the value LSB-first, and asserts `recovered == emitted`.

## Reduced width, stated honestly
Real DShot is 16 bits. Each recognised bit costs 8 instructions (two armed-edge TSTAMPs
gated by two WAITPINs — the single-armed-edge-capture constraint), so 16 bits need 130
words, over the 64-word flop program memory (AW=6). We therefore demonstrate a **7-bit**
DShot frame (`7·8+2 = 58` words; `2·7 = 14` timestamps ≤ the 16-entry RX FIFO) — exactly
as the clocked loopback reduced SPI-16→12 and Manchester-8→6 to fit the same memory. The
**capability** (recognise a multi-bit pulse-width-coded frame from edge timestamps on the
real chip) is what this proves; the bit count is a memory-depth limit (the SRAM
program-memory variant lifts it), not architectural.

## Run
```
cd /Users/barsat/PE-Chip
source local-flow/env.sh ; export PATH=_opam/bin:$PATH
bash test/dshot_loopback/run.sh
```
Result: **16/16 runs PASS** — 8 payloads (0x00, 0x7F, 0x55, 0x2A, 0x49, 0x3C, 0x01, 0x40)
× {RTL, sg13g2 gate netlist}, `recovered == emitted` for all. Nothing under `src/ lib/
rtl/` is modified; artefacts go to `/tmp`.
