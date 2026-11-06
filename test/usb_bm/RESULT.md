# USB packet-level on the BIGMEM transceiver (RTL)

Top: `tt_um_barsat_pe_chip_mt_hs_rx_bm` (src/pe_soc_mt_hs_rx_bigmem.v) -- the four-thread
transceiver (4 RX units + CRC verb + head-sort multi-apply) with thread 0 carrying a
512x32 SRAM program memory so the 213-word USB low-speed packet fits one thread.
Thread 0 owns pins 0,1 (USB D+/D-); threads 1-3 keep 32-word flop slots, parked on WAITPIN.

Third-party sigrok `usb_signalling`+`usb_packet` decode of the chip's own emitted D+/D-
(zero knowledge of our design), RTL simulation (rtl/sigrok_ext_emit_bm_tb.v):

```
SETUP token (85 words) :  PID SETUP, Address 10, Endpoint 0, CRC5 0x1B
DATA1 descriptor (213w):  PID DATA1, [ 12 01 10 01 00 00 00 08 ], CRC16 0x7711
```

The CRC16 0x7711 the decoder recovers equals the on-chip opcode-8 CRC verb's value.
This is USB packet-level on a transceiver-class top -- the case that overflows the
shipped 32-word-per-thread flop transceiver GDS now runs on a single SRAM-backed thread.

Reproduce:
```
iverilog -g2012 -DSIM -o /tmp/bm_usb.vvp rtl/sigrok_ext_emit_bm_tb.v \
  src/pe_soc_mt_hs_rx_bigmem.v src/sequencer.v src/pifo_headsort_rx.v \
  src/prog_mem_flop.v rtl/sram_behav_sim.v
vvp /tmp/bm_usb.vvp +PROG=test/usb_rtl/desc_eop.hex +NWORDS=213 +RUNCYC=12000
# then vcd_prep + sigrok usb_signalling,usb_packet on LINE0=DP LINE1=DM
```
