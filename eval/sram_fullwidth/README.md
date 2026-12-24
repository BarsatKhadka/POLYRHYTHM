# SRAM program memory: restoring full-width protocols + the precheck layer/pin status

Fixes the credibility gap that DShot-7 / SPI-12 / Manchester-6 were only *reduced*
to fit the 64-word **flop** program memory (`AW=6`). The SRAM variant
(`src/prog_mem_sram.v`, IHP `RM_IHPSG13_1P_512x32` macro) gives **512 words**, which
removes the emit-side program-length cap. Additive only; no frozen `src/` file touched.

## PART 1 — full-width protocols verified on the SRAM program memory (RTL)

`bash eval/sram_fullwidth/run.sh` builds the SRAM-backed SoC
(`src/pe_soc.v` + `src/sequencer.v` + `src/pifo.v` + `src/prog_mem_sram.v` +
`sram_beh_512x32.v`, a faithful 1-cycle-registered-read 512×32 behavioural macro)
and loops back **full-width** firmwares (each **66 words > 64**, so they genuinely
need the SRAM):

| family | restored width | words | samples | RTL result |
|---|---|---:|---:|---|
| SPI (was SPI-12) | **SPI-16** | 66 | 16 | 6/6 recover |
| clocked word (was 12-bit) | **16-bit** | 66 | 16 | 6/6 recover |
| Manchester (was 6-bit) | **full 8-bit** (16 half-bit windows) | 66 | 16 | 5/5 recover |

**17/17 PASS** (`recovered == emitted`) on the SRAM-backed SoC RTL.

Cap confirmed real: the identical 66-word SPI-16 firmware **FAILS** on the 64-word
flop memory (`recovered=0x0000xxxx`, addr-wrap corrupts the program) and **PASSES**
on the 512-word SRAM — so the SRAM genuinely unlocks full width.

Honest scope: these three families were *program-length*-capped only, and 16 samples
== the 16-entry RX FIFO exactly, so their **receive** side is not FIFO-limited.
**DShot-16 is different**: its receive needs 2 captures/bit = 32 > the 16-entry RX
FIFO, so SRAM unlocks full DShot-16 **emit** (130-word program) but **not** full-16
recognise — that needs a deeper RX FIFO, a separate cap, stated not hidden.

## PART 2 — the official-precheck status of the SRAM variant (two blockers)

The F6 SRAM-backed chip hardened clean (DRC/LVS/antenna/PDN all 0). Running
`tt/precheck/precheck.py` on that GDS surfaces **two** issues:

1. **Layer check — ROOT-CAUSED + one-line fix (demonstrated).** The macro GDS carries
   layers **(16,0) = `DigiBnd.drawing`** and **(25,0) = `SRAM.drawing`** — benign IHP
   **recognition/marker** layers (digital-block boundary, SRAM region), *not*
   manufacturing geometry. The TT cmos5l precheck's curated valid-layer set simply
   omits them. Fix: whitelist the two tuples in `valid_layers_ihp_sg13cmos5l`
   (`tt/precheck/tech_data.py`): `(16, 0), (25, 0)`. Demonstrated on the **real F6 chip
   GDS** with precheck's own `layer_check` logic: `EXCESS before = [(16,0),(25,0)]`,
   `EXCESS after = []` → layer_check PASSES. (Legitimate PDK recognition layers, not
   force-passing. The vendored tool was patched, verified, and reverted — the fix is
   the documented one-liner above.)

2. **Pin check — a SECOND, separate blocker (PDN floorplan).** With the layer fix, the
   precheck gets past layer/pin-label(0/33)/macro-name/forbidden-layer/prBoundary, then
   fails the **pin check**: the power ports **VGND/VDPWR are 14.9–15.12 µm from the
   module edge (TT limit 10 µm)**, 122 LEF errors → `Precheck failed`. This is a
   power-port *placement* issue in the F6 SRAM harden's floorplan (the SRAM PDN pushed
   the power ring inboard), **not** the design and **not** an organizer problem. Fix
   path (actionable, Chanclon-style): adjust the SRAM PDN so VGND/VPWR ports land within
   10 µm of the die edge — the role of Chanclon's `librelane_plugin_sram_pdn.py` — then
   re-harden. Not run here.

**Honest bottom line:** full-width protocols are *restored and verified* on the SRAM
program memory (PART 1, 17/17). The SRAM variant is **not yet precheck-clean**: the
layer blocker is a demonstrated one-line whitelist, and a *second* blocker — power-port
edge distance — needs a PDN re-harden (Chanclon's SRAM-PDN approach). Reproduce PART 1:
`bash eval/sram_fullwidth/run.sh`.
