# TEMPO / PE-Chip — Submission Pack

**Branch:** `feature/async-rx-reactive` · ships the four-thread **transceiver**
**Top module:** `tt_um_barsat_pe_chip_mt_hs_rx` · **Tiles:** 6×4 · **Clock:** 50 MHz (CLOCK_PERIOD 20 ns)

## 1. What the chip is
A four-thread, **zero-jitter** appointment-queue protocol **transceiver**. 4 sequencer
contexts round-robin into one shared **head-sort PIFO** with a 4-wide **multi-apply** fire
port (disjoint ownership masks ⇒ every due head fires the *same* cycle ⇒ exact zero
cross-thread jitter). On top of the shipped zero-jitter emit path, this top adds:
- a **9th additive `CRC` verb (opcode 8)** — the chip computes USB CRC on-chip, off the fire path;
- **per-thread asynchronous receive** — each thread has its own edge-capture (TSTAMP) + a
  16-entry RX FIFO, masked to that thread's owned pins, with a per-thread `WAITPIN`-empty
  sync and a `WAITPIN`-skip arbiter — so the four threads **receive four protocol classes
  concurrently and isolated**, not just emit.

It is a strict **superset** of the leaner CRC-only build (`mt_hs_crc_slew`): the emit /
zero-jitter datapath is byte-identical; receive and CRC are additive.

## 2. Physical signoff (`runs/wokwi`, reproduced in CI from `src/user_config.json`)
- 50 MHz **all-corner**: setup WS slow/typ/fast **+0.96 / +8.07 / +11.84 ns**; hold **+0.64 / +0.30 / +0.11 ns** (positive all corners).
- **0 max-slew, 0 max-cap, 0 route/Magic/KLayout DRC, LVS "Circuits match uniquely", 0 antenna.**
- 6×4 die, util **82.96%**, no legalization bust. Official **TT precheck PASSES** 🎉.
- `DESIGN_REPAIR_MAX_SLEW_PCT=65` + `PL_TARGET_DENSITY_PCT=55` in the config clear the
  slow-corner slew the extra RX logic added (STA still enforces the real library limit — not force-greened).
- **Honest margin note:** slow-corner setup is a *thin* **+0.96 ns** — positive and signed off,
  but much tighter than the CRC-only build's +5.92 ns. The density pull-back that eliminated
  the slew flags lengthened wires and ate setup margin. It closes; it rides closer to the edge.

## 3. Verification (all re-runnable, re-confirmed on this RTL)
- **Full `dune runtest`**: exit 0 (model / ISA / differential / cert suites).
- **Transceiver TBs** (9/9 pass, explicit `TB_RESULT PASS`): the **4×4 showcase** — 4 threads
  concurrently receive UART `0x53/0x2C` (pin0), SPI/clocked `0xA5/0xC3` (pin1/2), Manchester
  `0x3C/0xF0` (pin4), PWM/DShot `0x9B/0x66` (pin5), each byte **bit-identical solo-vs-concurrent,
  owned-bit-only (no cross-thread leaks)**; plus RX-FIFO, arbiter, telemetry, 4-thread, cover TBs.
- **Reactive isolation** (2-safety, on the real RTL): a thread's receive VALUE, reactive-output
  VALUE, and scheduled SAMPLE-capture TICK are **bit-identical under light vs busy sibling load**.
  (Honest: fire-when-ready reaction *latency* has a bounded 2–4-tick arbiter-bandwidth coupling — intrinsic, documented, not hidden.)
- **On-chip CRC**: `test/crc_cosim` RTL sequencer (Cyclesim) computes USB CRC16 = **0x7711** == emulator;
  `test/crc/` CRC-5/16/32 vs independent refs (incl. published CRC-32 0xCBF43926); USB
  bit-stuffer = **six**-ones (USB 2.0 §7.1.9), boundary-tested.
- **Mutation** (`formal/mutation_sweep/xl/sweep_rx2`): 161/181 killed = **89% raw / 100%
  equiv-adjusted**, **zero non-equivalent survivors** (all 20 survivors carry explicit
  provable-equivalence rationales). Beats the mt_hs base's 85.5%.
- **RTL proofs** (`formal/rtl_smtbmc/`): head==min, zero-jitter fire==due, sorted FIFO, insert/pin/head-mask confinement.
- **z3 model proofs** (`formal/*_z3.py`): isolation, timely, backpressure, min-sel, …
- **Proof-checking** (`formal/proofcheck/`): head-sort argmin bit-blasted to CNF, UNSAT, **drat-trim VERIFIED**.
- **RTL≡netlist equiv**: sorted-shift PIFO proven; the fire-path residual = the argmin min-tree
  (drat-trim proof-checked), **identical to the shipped PIFO** since `pifo_headsort_rx` is a
  byte-for-byte copy + two additive combinational taps.
- **cocotb `test` job**: RTL end-to-end test passes against the `_rx` top (exercises the byte-identical emit path).

## 4. Independent protocol decoding (third-party, not our oracle)
The emit path is byte-identical to the mt_hs base, so the independent-decoder tier carries over:
- **cocotbext** (reactive device models, real chip): I2C, SPI, UART.
- **sigrok libsigrokdecode** (real RTL emission): UART-8N1, UART9/Modbus, servo-PWM,
  SPI-mode0/SPI-12/clocked-byte/clocked-word/APA102/nibble/JTAG-TDI, IR-NEC, **USB packet-level**
  (PID/ADDR/CRC + descriptor), **1-Wire** (onewire_link/network), **LIN** (uart+lin).
- **Second-source from-spec** (no community decoder exists): DShot-16 (CRC-verified), 10BASE-T Manchester (IEEE).

## 5. CI (`tt-gds-action`)
`gds` hardens clean in CI (routing 0, Magic DRC clear, LVS match, flow complete). `test`
and `integration` green. **Known blocker:** the GitHub **Actions artifact-storage billing
quota** fails the GDS artifact *upload*, which skips `gl_test`/`precheck` in CI (both pass
locally — see §2). Fix is an account billing setting (raise the storage/spending limit or
wait for the cycle); it is not a design failure.

## 6. Paper
`paper/pe_chip.pdf` — compiles clean. Ships the transceiver as the primary submission;
receiver-evidence table incl. the independent-decoder tier; honest-limits section; vs-field head-to-head.

## 7. Honest limits (named, not hidden)
- **No FPGA / silicon** — simulation entry (vs marcosash, Humphrey).
- Slow-corner setup margin is thin (+0.96 ns) on the transceiver top; the CRC-only build is the conservative fallback (+5.92 ns).
- **Arbitrary** on-chip arithmetic beyond CRC/bit-stuff not added (one class moved on-chip).
- 10BASE-T worst-case on a four-thread lane needs 60 MHz (WRR gets 60 ns/edge at 50 MHz); single-thread sustains full rate at 50 MHz.
- On-chip Manchester recognition caps at ~167 ns half-bit (single capture unit per thread).
- Whole-SoC formal equiv doesn't converge (induction incompleteness); cake_lpr doesn't build here (drat-trim used).
- DALI (sigrok PD non-functional in this build), SSI/BiSS-C/PSI5 (sealed held-out, by design), CAN/S-PDIF (not emitted).

## 8. Reproduce
```
source local-flow/env.sh
python tt/tt_tool.py --harden --ihp --no-docker                       # RTL -> GDS (uses src/user_config.json) -> runs/wokwi
python tt/precheck/precheck.py --gds runs/wokwi/final/gds/tt_um_barsat_pe_chip_mt_hs_rx.gds --tech ihp-sg13cmos5l
bash tools/repro.sh                                                    # core verification suite
dune runtest                                                          # model/ISA/differential/cert suites
```
(macOS note: the precheck pin-label rule deck calls `nproc`; provide a shim that prints `sysctl -n hw.ncpu` if coreutils is absent.)
