# 10BASE-T on the real chip — true-timing Manchester TX + edge-timestamp RX recovery

This closes the 10BASE-T stretch goal to the extent the **RTL actually
demonstrates**, at the ACHIEVABLE resolution (not the fictional 100 MHz the
earlier `test/eth_10baset` model assumed). The resolution problem — a 50 ns
Manchester half-bit is 2.5 ticks at 50 MHz — is made integer-representable two
ways, both confirmed:

- **Enabler A (60 MHz):** 50 ns = **3 ticks** exactly (16.67 ns tick). Needs the
  design to close at 60 MHz — see the isolated run `src/runs/mt_hs_60` and the
  ROADMAP note.
- **Enabler B (DDR @ 50 MHz):** a negedge-selected output flop gives a 10 ns grid
  ⇒ 50 ns = 5 half-ticks, keeping the submission clock. See `eval/ddr/`.

We implement + verify at **enabler A** (HT = 3 ticks, 60 MHz), which needs no RTL
change — the chip is clock-agnostic; only the testbench clock period changes.

## What the RTL demonstrates (honest split)

### TX — the chip emits a true 10BASE-T Manchester line  ✅ (`../eth_10baset_tx`)
One firmware emits `[preamble 0x55 | SFD 0xD5 | payload]` Manchester-encoded on
`uo_out[0]` as pure timed SETs on the 3-tick half-bit grid. The testbench is an
oscilloscope on the pin: **measured half-bit = 50.00 ns**, and the emitted line
clock-recovers back to the exact sent frame for payloads {0x4A, 0x00, 0xFF, 0xC3}
(`recovered == sent`). So the on-chip **10BASE-T line timing + framing** is real on
`src/pe_soc.v` at 10 Mbit/s.

### RX — edge-timestamp capture + host clock recovery  ◐ (rate-limited, stated)
The firmware here emits a Manchester frame AND, in the same run, timestamps each
looped-back edge via the A3 **TSTAMP** unit; the TB reads the timestamps over the
A4 parallel port and does genuine clock recovery (T = min inter-edge interval,
1T/2T quantise, rebuild grid, decode).

- **Model self-check (`dune exec gen`): recovers the payload exactly at the true
  HT = 3** for all payloads. CRC32("123456789")=0xCBF43926 validated.
- **On real RTL:** the A3 edge-capture unit is **single-armed** and arms the
  instant the sequencer decodes a TSTAMP, so each edge needs a TSTAMP+WAITPIN
  re-arm loop (~10 cycles). Edges spaced below that floor collapse to a uniform
  ~10-tick cadence, erasing the 1T/2T distinction. Measured: the round-trip
  (`recovered == sent`) closes on RTL for **HT ≥ 10 ticks** (8/8 payloads); at
  **HT = 3 (true 10BASE-T) it does NOT** (uniform patterns pass, mixed fail).

So the on-chip **RX at full 10BASE-T line rate is a capture-unit limitation**, not
a timing-engine one: the chip emits the 50 ns line correctly, and recovers it from
on-chip edge timestamps for Manchester at a ~167 ns half-bit. A full-rate on-chip
receiver needs a multi-entry edge-capture unit (or the SAMPLE/DDR oversample path)
— named as the remaining gap, not claimed.

## Host / chip split (the paper's arithmetic thesis)
The chip is the **timing engine**: Manchester half-bit line timing, framing edges,
on-chip edge timestamps. **Arithmetic is host-side**: CRC32 (Ethernet FCS) and the
clock-recovery math off the captured timestamps. Full PHY/magnetics (line driver,
isolation transformer, link-pulse analog) remain **external hardware** — not
claimed here.

## Run
```
cd /Users/barsat/PE-Chip
source local-flow/env.sh ; export PATH=_opam/bin:$PATH
bash test/eth_10baset_tx/run.sh     # TX: 50 ns half-bit emit + recover == sent
bash test/eth_10baset_rtl/run.sh    # RX: model @HT=3 + RTL round-trip HT sweep
```
Additive only: nothing under `src/ lib/ rtl/` frozen files is modified; new TB in
`rtl/`, new firmware generators in `test/eth_10baset_{tx,rtl}/`, artefacts to `/tmp`.
