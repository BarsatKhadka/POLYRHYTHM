// pe_mt_hs_rx_t3_loopback_gl_tb.v -- GATE-LEVEL (routed + SDF) RECEIVE proof for the
// SUBMITTED transceiver netlist tt_um_barsat_pe_chip_mt_hs_rx.
//
// Pin-only (GL-safe) whole-chip loopback on THREAD 3 (own(3)=0x00E0 = pins 5,6,7, the
// only thread whose owned INPUT pins do not overlap the SPI host pins sck/mosi/cs/run).
// ONE firmware loaded into thread 3's 32-word slot EMITS a 3-bit pulse-width (DShot-class)
// frame on uo_out[5] and, in the SAME run, RECEIVES it: for every bit it arms a rising
// TSTAMP on pin5, drives the rising edge, WAITPINs pin5==1 (so thread 3's OWN edge-capture
// unit rxu[3] catches it and the program only advances if the receive succeeded), arms a
// falling TSTAMP, holds the bit width, drives falling, WAITPINs pin5==0. The frame on
// uo_out[5] therefore ONLY completes if the receive path works -- so a pin-only
// width-decode of uo_out[5] is a gate-level proof of RECEIVE (not just emit) on the exact
// submitted netlist. THE LOOPBACK WIRE is ui_in[5] <= uo_out[5] during run (cs=ui_in[2]=1,
// run=ui_in[3]=1 held fixed; sck/mosi idle because cs is high).
//
//   iverilog -g2012 -ginterconnect -DSIM -DFUNCTIONAL -gspecify -DGLSDF \
//     eval/gl/tb/pe_mt_hs_rx_t3_loopback_gl_tb.v <cmos5l_sane.v> <routed_rx.nl.v>
//   vvp a.out +sdf=<routed_corner.sdf> +PROG=<t3 hex> +NBITS=3 +THR=30 +EXP=5
`timescale 1ns/1ps
module pe_mt_hs_rx_bm_t3_loopback_gl_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in_r = 0;
  reg       loop_en = 0;                       // enable the pin5 loopback (run phase)
  wire [7:0] uo_out, uio_out, uio_oe;
  // THE LOOPBACK WIRE: chip output pin5 -> chip input pin5 (thread 3's owned pins)
  wire [7:0] ui_in  = loop_en ? {ui_in_r[7:6], uo_out[5], ui_in_r[4:0]} : ui_in_r;
  wire [7:0] uio_in = 8'b0;

  tt_um_barsat_pe_chip_mt_hs_rx_bm dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
`ifdef GLSDF
  reg [1023:0] _sdf;
  initial if ($value$plusargs("sdf=%s", _sdf)) $sdf_annotate(_sdf, dut);
`endif
  always #10 clk = ~clk;   // 50 MHz

  reg [1023:0] progfile;
  integer NBITS, THR;
  reg [31:0] EXP;
  reg [31:0] prog [0:31];         // the 32-word thread-3 program
  reg [31:0] img  [0:639];        // bm SPI image: thread3 flop region = words 320..351
  integer wi, bi, k, nwords;

  reg running = 0;
  integer tcyc = 0;
  reg prev = 0;
  integer rise_c, bitn;
  reg [31:0] recovered;
  always @(posedge clk) if (running) tcyc <= tcyc + 1;

  task spi_bit(input b); begin
    ui_in_r[1] = b; @(negedge clk); ui_in_r[0] = 1;
    repeat (3) @(negedge clk); ui_in_r[0] = 0; repeat (3) @(negedge clk);
  end endtask

  // width-decode uo_out[5] (thread3 emit pin) with a TB-local counter (alignment-free)
  always @(posedge clk) if (running) begin
    if (uo_out[5] && !prev) rise_c = tcyc;
    if (!uo_out[5] && prev) begin
      if (bitn < NBITS) begin
        if ((tcyc - rise_c) >= THR) recovered[bitn] = 1'b1;
        bitn = bitn + 1;
      end
    end
    prev = uo_out[5];
  end

  integer errors = 0;
  initial begin
    if (!$value$plusargs("NBITS=%d", NBITS)) NBITS = 3;
    if (!$value$plusargs("THR=%d",   THR))   THR   = 30;
    if (!$value$plusargs("EXP=%h",   EXP))   EXP   = 32'h5;
    if (!$value$plusargs("PROG=%s",  progfile)) begin
      $display("TB_RESULT FAIL: no +PROG"); $finish; end
    for (k = 0; k < 32;  k = k + 1) prog[k] = 32'h0;
    for (k = 0; k < 640; k = k + 1) img[k]  = 32'h0;
    $readmemh(progfile, prog);
    // place the thread-3 program in SPI image words 96..127 (load_thread = addr[6:5] == 3)
    for (k = 0; k < 32; k = k + 1) img[320 + k] = prog[k];  // bm: thread3 at 320
    recovered = 32'b0; bitn = 0; rise_c = 0;

    // power-on reset-hold so reset propagates through the interconnect-delayed netlist
    ui_in_r = 8'b0; ui_in_r[2] = 1; rst_n = 0;      // cs high, load mode
    repeat (64) @(negedge clk); rst_n = 1; repeat (32) @(negedge clk); ui_in_r[2] = 0;

    // SPI-load all 128 words (thread3 program in 320..351 on bm loader)
    for (wi = 0; wi < 352; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(img[wi][bi]);
    ui_in_r[2] = 1; repeat (4) @(negedge clk);       // cs high: end load

    // RUN: enable the pin5 loopback, assert run; frame completes only if receive works
    loop_en = 1;
    ui_in_r[3] = 1; running <= 1;
    repeat (8000) @(negedge clk);

    if (bitn < NBITS) begin errors = errors + 1;
      $display("TB_RESULT FAIL: thread3 emitted only %0d/%0d bit-pulses -- receive (WAITPIN loopback) did not complete on the netlist", bitn, NBITS); end
    else if ((recovered & ((32'b1<<NBITS)-1)) !== (EXP & ((32'b1<<NBITS)-1))) begin
      errors = errors + 1;
      $display("TB_RESULT FAIL: thread3 recovered=0x%0X expected=0x%0X (nbits=%0d)", recovered, EXP, NBITS); end
    else
      $display("TB_RESULT PASS: thread3 EMITTED + RECEIVED a %0d-bit pulse-width frame via its OWN edge-capture unit on the routed GL netlist (pin5 loopback), scope-recovered=0x%0X == payload", NBITS, recovered & ((32'b1<<NBITS)-1));
    $finish;
  end
  initial begin #60000000; $display("TB_RESULT FAIL: timeout"); $finish; end
endmodule
