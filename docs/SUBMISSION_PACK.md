# TEMPO / PE-Chip — Submission Pack

**Branch:** `submission/real-soc-track1` · **HEAD:** `45c7884` (ships on-chip CRC)
**Top module:** `tt_um_barsat_pe_chip_mt_hs` · **Tiles:** 6×4 · **Clock:** 50 MHz (CLOCK_PERIOD 20 ns)

## 1. What the chip is
A four-thread, **zero-jitter** appointment-queue protocol emulator: 4 sequencer contexts
round-robin into one shared **head-sort PIFO** with a 4-wide **multi-apply** fire port
(disjoint ownership masks ⇒ every due head fires the *same* cycle ⇒ exact zero
cross-thread jitter). 8-verb timing ISA **+ a 9th additive `CRC` verb (opcode 8)** —
the chip now computes USB CRC on-chip, off the fire path.

## 2. Physical signoff (`src/runs/mt_hs_crc_slew`, reproduced in CI from `src/user_config.json`)
- 50 MHz **all-corner**: setup WS slow/typ/fast **+5.92 / +9.67 / +11.88 ns**; hold positive all corners.
- **0 max-slew, 0 max-cap, 0 route/Magic/KLayout DRC, LVS "Circuits match uniquely", 0 antenna.**
- 6×4 die, util 68.5%. Official **TT precheck PASSES** 🎉.
- `DESIGN_REPAIR_MAX_SLEW_PCT=50` in the config clears the 2 slow-corner slew flags the
  CRC cells added (STA still enforces the real library limit — not force-greened).

## 3. Verification (all re-runnable)
- **RTL proofs** (`formal/rtl_smtbmc/`): 12/12 on the real `src/*.v` — head==min, zero-jitter
  fire==due, sorted FIFO, insert/pin/head-mask confinement; 5 non-vacuity teeth.
- **z3 model proofs** (`formal/*_z3.py`): 13/13 (isolation, timely, backpressure, min-sel, …).
- **Proof-checking** (`formal/proofcheck/`): head-sort argmin bit-blasted to CNF, UNSAT,
  **drat-trim VERIFIED** (+ LRAT emitted; cake_lpr-ready). Anti-vacuity mutant SAT.
- **RTL≡netlist equiv**: sorted-shift PIFO proven; head-sort residual = argmin tree (proof-checked).
- **Differential fuzz**: RTL sequencer ≡ emulator, 3000/3000 programs, 0 mismatch; execsim 5/5.
- **Mutation**: 206/241 killed, **no genuine scheduling-datapath survivor** (survivors provably equivalent).
- **RTA** (`formal/rta/`): 3-way response-time analysis, exact-zero concurrent bound.
- **On-chip CRC**: `test/crc_cosim` RTL sequencer computes USB CRC16 = **0x7711** == emulator;
  `test/crc/` CRC-5/16/32 vs independent refs (incl. published CRC-32 0xCBF43926); USB
  bit-stuffer = **six**-ones (USB 2.0 §7.1.9), boundary-tested.
- **Full `dune runtest`**: exit 0 (1071 lines).

## 4. Independent protocol decoding (third-party, not our oracle)
- **cocotbext** (reactive device models, real chip): I2C, SPI, UART.
- **sigrok libsigrokdecode** (real RTL emission): UART-8N1, UART9/Modbus, servo-PWM,
  SPI-mode0/SPI-12/clocked-byte/clocked-word/APA102/nibble/JTAG-TDI (chip's own clock),
  IR-NEC, **USB packet-level** (PID/ADDR/CRC + descriptor), **1-Wire** (onewire_link/network),
  **LIN** (uart+lin).
- **Second-source from-spec** (no community decoder exists): DShot-16 (CRC-verified), 10BASE-T Manchester (IEEE).

## 5. CI (`tt-gds-action`)
`gds` hardens clean in CI (routing 0, Magic DRC clear, LVS match, flow complete). `test`
and `integration` green. **Known blocker:** the GitHub **Actions artifact-storage billing
quota** fails the GDS artifact upload, which skips `gl_test`/`precheck` in CI (both pass
locally). Fix is a billing setting (raise the storage/spending limit or wait for the cycle).

## 6. Paper
`paper/pe_chip.pdf` — compiles clean. Receiver-evidence table incl. the independent-decoder
tier; honest-limits section; vs-field head-to-head.

## 7. Honest limits (named, not hidden)
- **No FPGA / silicon** — simulation entry (vs marcosash, Humphrey).
- **Arbitrary** on-chip arithmetic beyond CRC/bit-stuff not added (one class moved on-chip).
- 10BASE-T worst-case on a four-thread lane needs 60 MHz (WRR gets 60 ns/edge at 50 MHz); single-thread sustains full rate at 50 MHz.
- Whole-SoC formal equiv doesn't converge (induction incompleteness); cake_lpr doesn't build here (drat-trim used).
- DALI (sigrok PD non-functional in this build), SSI/BiSS-C/PSI5 (sealed held-out, by design), CAN/S-PDIF (not emitted).

## 8. Reproduce
```
source local-flow/env.sh
python tt/tt_tool.py --harden --ihp --no-docker     # RTL -> GDS (uses user_config.json)
bash tools/repro.sh                                  # core verification suite
dune runtest                                         # model/ISA/differential/cert suites
```
