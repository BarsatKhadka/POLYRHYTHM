// pe_soc_mt_hs_bigmem_proto_tb.v -- PROTOCOL EMIT + RECOVER on ONE THREAD of the
// grown four-thread submission engine (src/pe_soc_mt_hs_bigmem.v, 64 words/thread).
//
// A single-thread loopback_rtl protocol firmware (<=64 words) is loaded into
// THREAD 0 (owned pin = uo_out[0]) over the SPI host port, and run. Thread 0 EMITS
// the protocol waveform on uo_out[0]. This TB is the recogniser/scope: it samples
// uo_out[0] at each bit-centre (window w centre = w*P + P/2 in the chip time base
// dut.tb) and reconstructs the payload LSB-in-sample-order, then asserts
// recovered == EXP (the value the frozen-ISA generator emitted + emulator
// self-checked). recovered == emitted => the real four-thread RTL ran the protocol.
//
// NOTE (honest scope): the mt_hs variant has NO on-chip A3 SAMPLE / A4 RX-FIFO
// recognition path (that is a single-thread pe_soc.v feature). So this demonstrates
// thread0 EMISSION recovered by the TB scope, not on-chip recognition. The firmware's
// SAMPLE appointments target pin8, which own(thread0)=0x0001 masks to a no-op, so
// they do not disturb the pin0 emission.
//
//   iverilog -g2012 -DSIM rtl/pe_soc_mt_hs_bigmem_proto_tb.v \
//     src/pe_soc_mt_hs_bigmem.v src/sequencer.v src/prog_mem_flop.v \
//     eval/headsort/pifo_headsort.v
//   vvp a.out +PROG=<hex> +NWORDS=n +NSAMP=n +P=p +W0=w0 +EXP=hex
`timescale 1ns/1ps
module mt_hs_bigmem_proto_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;

  tt_um_barsat_pe_chip_mt_hs_bigmem dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;   // 50 MHz

  reg [1023:0] progfile;
  integer NWORDS, NSAMP, P, W0;
  reg [31:0] EXP;
  reg [31:0] prog [0:63];
  reg [31:0] recovered;
  integer wi, bi, k;

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  // Capture uo_out[0] at the exact bit-centre of each sampled window, in dut.tb
  // units: centre(w) = w*P + P/2, for w = W0 .. W0+NSAMP-1. Store LSB-in-order.
  reg [31:0] capbit;
  integer ci;
  always @(posedge clk) if (dut.started) begin
    for (ci = 0; ci < NSAMP; ci = ci + 1)
      if (dut.tb == ((W0 + ci) * P + (P / 2))) capbit[ci] = uo_out[0];
  end

  integer errors = 0;
  initial begin
    if (!$value$plusargs("NWORDS=%d", NWORDS)) NWORDS = 0;
    if (!$value$plusargs("NSAMP=%d",  NSAMP))  NSAMP  = 0;
    if (!$value$plusargs("P=%d",      P))      P      = 0;
    if (!$value$plusargs("W0=%d",     W0))     W0     = 0;
    if (!$value$plusargs("EXP=%h",    EXP))    EXP    = 32'hDEAD;
    if (!$value$plusargs("PROG=%s",   progfile)) begin
      $display("TB_RESULT FAIL: no +PROG=<hex>"); $finish; end
    for (k = 0; k < 64; k = k + 1) prog[k] = 32'h0;
    capbit = 32'b0;
    $readmemh(progfile, prog);

    // reset, load firmware into THREAD 0 (load_addr 0..NWORDS-1 -> thread0, words 0..)
    ui_in = 8'b0; ui_in[2] = 1; rst_n = 0;
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < NWORDS; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);

    // run: thread0 emits on uo_out[0]
    ui_in[3] = 1;
    repeat (4000) @(negedge clk);           // past whole frame + all sample centres

    recovered = capbit;
    if ((recovered & ((32'b1<<NSAMP)-1)) !== (EXP & ((32'b1<<NSAMP)-1))) begin
      errors = errors + 1;
      $display("TB_RESULT FAIL: recovered=0x%04X expected=0x%04X (nsamp=%0d P=%0d W0=%0d)",
               recovered, EXP, NSAMP, P, W0);
    end else
      $display("TB_RESULT PASS: thread0 emitted, scope-recovered=0x%04X == emitted (nsamp=%0d P=%0d)",
               recovered, NSAMP, P);
    $finish;
  end
  initial begin #8000000; $display("TB_RESULT FAIL: timeout"); $finish; end
endmodule
