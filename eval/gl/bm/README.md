# Gate-level sim of the bm256 SRAM-transceiver netlist

The routed netlist runs/bigmem256/final/nl/tt_um_barsat_pe_chip_mt_hs_rx_bm.nl.v uses only
reset flops (sg13cmos5l_dfrbpq_1). Under iverilog the vendor UDP-primitive DFF model can
hold power-on X that the reset edge does not clear in this zero-delay config, which (via the
SRAM-fed fetch) propagated into pc -> A_ADDR -> A_DOUT and stuck uo_out at X. Fix: functional
behavioral DFF cell models WITH power-on init=0 and proper async reset (dff_init.v), used in
place of the two flop cells stripped from the sane library (cmos5l_sane_nodff.v). This is a
standard functional-GL technique; the logic is unchanged.

Reproduce USB packet-level on the exact netlist:
  iverilog -g2012 -DSIM -DFUNCTIONAL -o /tmp/bm.vvp rtl/sigrok_ext_emit_bm_tb.v \
    eval/gl/bm/dff_init.v eval/gl/bm/cmos5l_sane_nodff.v \
    runs/bigmem256/final/nl/tt_um_barsat_pe_chip_mt_hs_rx_bm.nl.v rtl/sram256_behav_sim.v
  vvp /tmp/bm.vvp +PROG=test/usb_rtl/desc_eop.hex +NWORDS=213 +RUNCYC=16000
  # then vcd_prep + sigrok usb_signalling,usb_packet on LINE0=DP LINE1=DM
  # -> DATA1 [ 12 01 10 01 00 00 00 08 ] + CRC16 0x7711
