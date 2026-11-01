// certsound_tb.v -- E9 RTL cross-check: load ONE certified firmware over the SPI
// host port into the real pe_soc, run it, and read the sticky `late` flag out of
// the DUT. The OCaml driver (certsound_test.ml) picks ~20 small certified programs
// from the soundness corpus and runs this testbench once per program (iverilog is
// slow, so the RTL set is deliberately tiny -- the millions-strong check lives in
// the in-OCaml late-flag model; this ties that model to the actual gates).
//
// The program comes in via +prog=<hexfile> ($readmemh, 64 words, zero-padded) so
// one compiled vvp image serves every program; +runcyc=<n> sets the run length.
// The chip's `late` register (src/pe_soc.v) is read through a hierarchical ref.
//
// Build: iverilog -g2012 -DSIM -o <out> test/certsound/certsound_tb.v \
//          src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v
`default_nettype none
`timescale 1ns/1ps
module certsound_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi;
  reg [31:0] prog [0:63];
  reg [1023:0] progfile;
  integer runcyc;

  tt_um_barsat_pe_chip dut (
      .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
      .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));

  always #10 clk = ~clk;   // 50 MHz

  // one SPI word bit (MSB-first), matching the SoC's shift-left loader
  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  initial begin
    for (wi = 0; wi < 64; wi = wi + 1) prog[wi] = 32'd0;
    if (!$value$plusargs("prog=%s", progfile)) begin
      $display("TB_RESULT FAIL: no +prog=<hexfile> given"); $finish;
    end
    if (!$value$plusargs("runcyc=%d", runcyc)) runcyc = 20000;
    $readmemh(progfile, prog);

    // reset in load mode (run=0), cs high -> load_addr = 0
    ui_in = 8'b0; ui_in[2] = 1;
    rst_n = 0; repeat (4) @(negedge clk); rst_n = 1;
    // cs low: stream all 64 words over SPI
    ui_in[2] = 0;
    for (wi = 0; wi < 64; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1;                      // done loading
    repeat (4) @(negedge clk);
    ui_in[3] = 1;                      // run
    repeat (runcyc) @(negedge clk);

    // dut.late is the sticky overdue-appointment flag (src/pe_soc.v):
    //   if (fire && tb_diff != 0) late <= 1;   -- set iff an appointment fired
    //   with the time base PAST its key. For a certified firmware it must stay 0.
    $display("TB_LATE=%0d", dut.late);
    if (dut.late === 1'b0) $display("TB_RESULT PASS: late=0 on real RTL");
    else                   $display("TB_RESULT FAIL: late=1 on real RTL");
    $finish;
  end
endmodule
`default_nettype wire
