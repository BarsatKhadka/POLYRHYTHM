# Verification campaign — the exact submitted GDS

Top: `tt_um_barsat_pe_chip_mt_hs_rx` (four-thread transceiver: zero-jitter emit +
on-chip CRC + 4× async receive). Routed netlist
`runs/wokwi/final/nl/tt_um_barsat_pe_chip_mt_hs_rx.nl.v`, md5
`ee735af5547f5b758a3e2c0163d5dc59`. This is the honest, reproducible status of
what passes **on the exact GDS/netlist** vs. what is demonstrated on a TEMPO build
but not on this specific memory instance. Nothing here is force-green.

## 1. The GDS contains all four transceivers + CRC — demonstrated

- `rxu[0..3]` (four independent edge-capture + 16-entry RX-FIFO units) and the
  opcode-8 CRC decode are structurally present in the routed netlist.
- Gate-level functional tests on the **exact netlist** (`eval/gl/tb/*_gl_tb.v` with
  `cmos5l_sane.v`): emit (0x55), four-way concurrent receive + per-thread isolation,
  value receive/read-back, bit-exact 2-safety, CRC `0x7711`.
- RTL↔netlist conformance co-sim: 4/4 bit-identical.
  Reproduce: `bash eval/gl/cosim_rtl_vs_gl.sh`

## 2. Gate-level mutation campaign — COMPLETE

`python3 eval/gl/mutate/mutate_netlist.py runs/wokwi/final/nl/tt_um_barsat_pe_chip_mt_hs_rx.nl.v eval/gl/build_routed/cmos5l_sane.v 16`
→ **3/16 = 18% killed**; every kill lands in the CRC (0x7711) or four-way receive
test. Low raw rate is by construction (random cell in a 73k-cell netlist). See
`eval/gl/mutate/RESULTS.md`. High-coverage fault argument = RTL-side source-mutation
sweep (receive datapath 161/181 = 89% raw, 100% equiv-adjusted), bit-identical to
this netlist via the conformance co-sim.

## 3. Third-party protocol decode — complete across protocols

Suite on the shipped transceiver top (`test/sigrok_ext/run_all_rx.sh`): live result
**51/53 decoder assertions PASS**. Every protocol family third-party-decodes on the
exact shipped top — UART-8N1, UART9/Modbus, servo-PWM, SPI/clocked-byte/APA102/
nibble/SPI-12/12-bit-word, JTAG-TDI, 1-Wire, LIN, plus reactive cocotbext UART/SPI/I2C —
**except low-speed USB packet-level**, which reaches signalling level (SOP + J/K NRZI)
on the transceiver but needs more than a 32-word thread for its full 66–213-word
NRZI/bit-stuff/CRC packet.

### USB is a memory-capacity limit, NOT a capability gap

USB packet-level runs end-to-end on the SRAM-memory TEMPO build (same ISA, sequencer,
emit datapath), decoded by third-party sigrok `usb_packet` with zero knowledge of our
design (`test/sigrok_ext/run_usb_packet.sh`, live result):

```
setup_eop : PID SETUP, Address 10, Endpoint 0, CRC5 0x1B          PASS
desc_eop  : PID DATA1, [ 12 01 10 01 00 00 00 08 ], CRC16 0x7711  PASS
```

The CRC16 `0x7711` the decoder recovers is the same value the on-chip opcode-8 CRC verb
computes (`test/crc_cosim`). So the TEMPO architecture handles USB fully; the submitted
32-word-thread flop GDS cannot *hold* the firmware. Closing USB on the submission instance
means hardening the SRAM-program-memory variant — achievable, not done in this GDS.

## 4. Formal whole-SoC RTL≡netlist equivalence — does NOT converge (honest)

k-induction cannot close the wide free-running 32-bit counters (now/shifter/pc):
9724 unproven whole-SoC, **zero disproven**. Open-source-prover limit (commercial LEC
closes it only with datapath abstraction). Honest substitute = the §1 conformance
co-sim on the exact netlist. Combinational transition logic *is* proven
(`equiv_simple`, 1042 cells on the sequencer); the PIFO RTL≡netlist is proven
(`equiv_induct`, 3537/3537). See `formal/TRUST.md`.

## Bottom line

On the exact submitted GDS: all four transceivers + CRC present and exercised;
mutation campaign complete; every protocol third-party-decoded except USB packet-level,
which is memory-bound (passes at signalling level on the GDS, full packet-level on the
SRAM variant). The two items not closed on this exact instance — USB packet-level and
whole-SoC formal convergence — are stated as limits, not worked around.
