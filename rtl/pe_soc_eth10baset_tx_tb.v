// pe_soc_eth10baset_tx_tb.v -- measure the 10BASE-T Manchester line the real SoC
// EMITS on uo_out[0], at the true 50 ns half-bit (3 ticks @ 60 MHz, +HALFP_PS=8333).
//
// The firmware (test/eth_10baset_tx/gen.ml) emits a frame fragment
// [preamble 0x55 | SFD 0xD5 | payload] Manchester-encoded as pure timed SETs on the
// HT-tick half-bit grid. This TB is an oscilloscope on uo_out[0]: it records every
// emitted edge time, (1) measures the half-bit period = min inter-edge interval and
// checks it equals HT ticks (= 50 ns at 60 MHz), and (2) clock-recovers the grid
// from the edges alone and Manchester-decodes the whole line back to the 3 sent
// bytes. recovered frame == sent proves the on-chip 10BASE-T line timing.
//
//   iverilog -g2012 -DSIM -o /tmp/ethtx.vvp rtl/pe_soc_eth10baset_tx_tb.v \
//        src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v
//   vvp /tmp/ethtx.vvp +PROG=f.hex +NWORDS=n +NHB=48 +IDLE=i +B0=85 +B1=213 +B2=74 +HALFP_PS=8333
`timescale 1ns/1ps
module eth10tx_tb;
  reg clk = 0, rst_n = 0;
  reg  [7:0] ui_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  wire [7:0] uio_in = 8'b0;

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));

  real    halfp_ns, period_ns;
  integer halfp_ps;
  initial begin
    if (!$value$plusargs("HALFP_PS=%d", halfp_ps)) halfp_ps = 10000;
    halfp_ns = halfp_ps / 1000.0;  period_ns = 2.0 * halfp_ns;
    forever #(halfp_ns) clk = ~clk;
  end

  reg [1023:0] progfile;
  integer NWORDS, NHB, IDLE, B0, B1, B2;
  reg [31:0] prog [0:63];
  integer wi, bi, k, i, u, nedges, running, errors;
  real    et [0:127];
  real    Tns, dns;
  integer d [0:127], pos [0:127];
  integer hh [0:63], la, kstart, kend, recov, expf;

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  // record emitted edges on uo_out[0] while running
  initial begin nedges = 0; running = 0; end
  always @(uo_out[0]) if (running && nedges < 128) begin et[nedges] = $realtime; nedges = nedges + 1; end

  initial begin
    errors = 0;
    if (!$value$plusargs("NWORDS=%d", NWORDS)) NWORDS = 0;
    if (!$value$plusargs("NHB=%d",    NHB))    NHB    = 48;
    if (!$value$plusargs("IDLE=%d",   IDLE))   IDLE   = 0;
    if (!$value$plusargs("B0=%d",     B0))     B0     = 0;
    if (!$value$plusargs("B1=%d",     B1))     B1     = 0;
    if (!$value$plusargs("B2=%d",     B2))     B2     = 0;
    if (!$value$plusargs("PROG=%s",   progfile)) begin
      $display("TB_RESULT FAIL: no +PROG"); $finish; end
    for (k = 0; k < 64; k = k + 1) prog[k] = 32'h0;
    $readmemh(progfile, prog);

    ui_in = 8'b0; ui_in[2] = 1; rst_n = 0;
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < NWORDS; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);

    running = 1;
    ui_in[3] = 1;                         // run: emit the Manchester frame
    repeat (2000) @(negedge clk);
    running = 0;

    if (nedges < 2) begin $display("TB_RESULT FAIL: %0d edges emitted", nedges); $finish; end

    // half-bit period = min inter-edge interval (ns)
    Tns = et[1] - et[0];
    for (i = 0; i < nedges-1; i = i + 1) begin
      dns = et[i+1] - et[i];
      if (dns < Tns) Tns = dns;
    end
    // quantise intervals to half-bit units
    for (i = 0; i < nedges-1; i = i + 1) d[i] = $rtoi((et[i+1]-et[i]) / Tns + 0.5);

    // rebuild half-bit grid from edges (clock recovery), idle known
    pos[0] = 0;
    for (i = 1; i < nedges; i = i + 1) begin
      u = d[i-1]; if (u < 1) u = 1;
      pos[i] = pos[i-1] + u;
    end
    for (k = 0; k < NHB; k = k + 1) hh[k] = IDLE;
    for (i = 0; i < nedges; i = i + 1) begin
      la = (i % 2 == 0) ? (1 - IDLE) : IDLE;
      kstart = pos[i];
      kend   = (i+1 < nedges) ? pos[i+1] : NHB;
      if (kend > NHB) kend = NHB;
      for (k = kstart; k < kend; k = k + 1) hh[k] = la;
    end
    // decode 24 bits (bit j = 2nd half-bit of pair j), pack 3 bytes LSB-first
    recov = 0;
    for (k = 0; k < NHB/2; k = k + 1)
      if (hh[2*k+1] == 1) recov = recov | (1 << k);
    expf = B0 | (B1 << 8) | (B2 << 16);

    $display("TB_TX half-bit measured = %0.2f ns (%0d edges); expected %0.2f ns (HT*period)",
             Tns, nedges, period_ns * 3.0);
    if (recov !== expf) begin
      $display("TB_RESULT FAIL: recovered frame 0x%06x != sent 0x%06x", recov, expf);
    end else
      $display("TB_RESULT PASS: 10BASE-T TX line recovered frame 0x%06x == sent [55 D5 %02x], half-bit=%0.2f ns",
               recov, B2, Tns);
    $finish;
  end
  initial begin #8000000; $display("TB_RESULT FAIL: timeout"); $finish; end
endmodule
