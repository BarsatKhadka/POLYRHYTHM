# SRAM-backed transceiver harden (tt_um_barsat_pe_chip_mt_hs_rx_bm) at 6x4

Goal: close USB packet-level on a transceiver-class GDS by giving thread 0 a 512x32 SRAM
program memory (holds the 213-word USB firmware) while keeping the 4 RX units + CRC +
head-sort. SRAM macro recipe = kdp1965/ihp-um-janestreet-prism (prism) PDN plugins.
Run dirs: runs/bigmem (attempt 1), runs/bigmem2 (attempt 2). The submitted flop GDS in
runs/wokwi is untouched.

## Attempt 1 (src/config_bigmem.json: setup margin 0.3, slew pct 65, density 55)

Full flow to a routed GDS (runs/bigmem/final/gds/). Honest signoff:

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
negative at 20 ns; slew/cap/fanout need cleanup. Attempt 1 ROUTES and is LVS/DRC clean
but is NOT signoff-clean (unlike the flop transceiver: slow +0.96, 0 slew/cap/DRC).

This is the honest cost of a wide SRAM in the fetch path at 6x4 / 50 MHz slow corner --
not force-green.

## Attempt 2 (src/config_bigmem2.json: setup margin 0.9/0.6, slew pct 40, density 50)

Timing-recovery retry. Result: **WORSE** -- slow setup -2.01 ns (vs -0.71), max slew 24
(vs 4), cap 15, fanout 388; LVS still clean, DRC 0. The aggressive setup margin + lower
density added buffering/congestion that *increased* slow-corner delay. This confirms the
critical path is NOT wire-RC the resizer can fix: it is the SRAM's fixed slow-corner
clock-to-Q plus the sequencer instruction-decode logic depth. Buffering adds delay, not
slack.

## Conclusion (honest)

The SRAM-backed transceiver **builds into a routed, LVS-clean, DRC-0 GDS that runs USB
packet-level** (RTL third-party decode proven), but it **does not meet slow-corner setup
at 6x4 / 50 MHz** -- best -0.71 ns (attempt 1). The flop transceiver remains the clean
submission (slow +0.96 ns, 0 slew/cap/DRC, precheck PASS). USB-on-the-exact-GDS is thus a
genuine memory+timing limit at this tile budget, not force-greenable.

The only path that would close it is microarchitectural: register the SRAM read output
(a pipelined 2-cycle fetch) so the macro clock-to-Q leaves the decode cone. That needs
sequencer changes and re-verification of the zero-jitter timing analysis -- a larger
change than a config retune, deferred unless we decide to make the SRAM transceiver the
submission.
