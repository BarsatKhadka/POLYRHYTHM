# SRAM-backed transceiver harden (tt_um_barsat_pe_chip_mt_hs_rx_bm) at 6x4

Goal: close USB packet-level on a transceiver-class GDS by giving thread 0 a 512x32 SRAM
program memory (holds the 213-word USB firmware) while keeping the 4 RX units + CRC +
head-sort. SRAM macro recipe = kdp1965/ihp-um-janestreet-prism (prism) PDN plugins.
Config: src/config_bigmem.json. Run dir: runs/bigmem (the submitted flop GDS in
runs/wokwi is untouched).

## Attempt 1 (src/config_bigmem.json: setup margin 0.3, slew pct 65, density 55)

The flow ran end-to-end (step 74/74) and produced a routed GDS
(runs/bigmem/final/gds/tt_um_barsat_pe_chip_mt_hs_rx_bm.gds). Honest signoff:

| check                 | result |
|-----------------------|--------|
| LVS                   | CLEAN (0 device/net/pin differences) |
| KLayout DRC           | 0 |
| route DRC / antenna   | 0 / 0 |
| setup slow (1p08/125C)| **-0.71 ns  (VIOLATED)** |
| setup typ / fast      | +7.22 / +11.14 ns |
| hold all corners      | +0.61 / +0.29 / +0.09 ns (met) |
| max cap               | 15 (all corners) |
| max slew              | 4 slow / 2 typ / 0 fast |
| max fanout            | 385 |
| magic illegal overlap | 22 |
| instance area / util  | 899,393 um2 / 80.3% |

Worst setup path: SRAM clock-to-Q (threads[0].mem_sram.u_mem) -> sequencer instruction
decode -> flop. Putting the 416x191 um SRAM in the fetch path pushes slow-corner setup
negative at 20 ns; slew/cap/fanout need cleanup. So attempt 1 ROUTES and is LVS/DRC clean
but is NOT signoff-clean (unlike the flop transceiver: slow +0.96, 0 slew/cap/DRC).

This is the honest cost of a wide SRAM in the fetch path at 6x4 / 50 MHz slow corner --
not force-green. Attempt 2 (setup margin 0.9, slew pct 40, density 50) is a timing-recovery
retry; result appended below when it completes.
