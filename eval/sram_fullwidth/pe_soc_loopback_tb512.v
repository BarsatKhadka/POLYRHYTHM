// pe_soc_loopback_tb512.v -- identical to rtl/pe_soc_loopback_tb.v but with a
// 512-WORD staging array, so firmwares that exceed the 64-word FLOP program memory
// (full-width SPI-16 / Manchester-8 / 16-bit clocked word, ~66 words each) load into
// the SRAM-backed program memory. Same black-box emit->loopback->SAMPLE->A4-readback
// path. Compile with src/pe_soc.v + src/prog_mem_sram.v + the behavioural 512x32
// SRAM model (eval/sram_fullwidth/sram_beh_512x32.v). SPDX: Apache-2.0
`timescale 1ns/1ps
module loopback_tb;
  reg clk = 0, rst_n = 0;
  reg  [7:0] ui_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  wire [7:0] uio_in = {7'b0, uo_out[0]};   // loopback: uo_out[0] -> uio_in[0]

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));

  always #10 clk = ~clk;   // 50 MHz

  reg [1023:0] progfile;
  integer NWORDS, NSAMP;
  reg [31:0] EXP;
  reg [31:0] prog [0:511];        // <-- 512 words (vs 64 in the flop TB)
  reg [31:0] recovered;
  integer wi, bi, k, errors;
  reg [15:0] word;
  reg [31:0] mask;

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  initial begin
    errors = 0;
    if (!$value$plusargs("NWORDS=%d", NWORDS)) NWORDS = 0;
    if (!$value$plusargs("NSAMP=%d",  NSAMP))  NSAMP  = 0;
    if (!$value$plusargs("EXP=%h",    EXP))    EXP    = 32'hDEAD;
    if (!$value$plusargs("PROG=%s",   progfile)) begin
      $display("TB_RESULT FAIL: no +PROG=<hex> given"); $finish;
    end
    for (k = 0; k < 512; k = k + 1) prog[k] = 32'h0;
    $readmemh(progfile, prog);

    ui_in = 8'b0; ui_in[2] = 1; rst_n = 0;
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < NWORDS; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);

    ui_in[3] = 1;
    repeat (2000) @(negedge clk);

    recovered = 32'b0;
    ui_in[7] = 1'b0;
    for (k = 0; k < NSAMP; k = k + 1) begin
      ui_in[4] = 1; repeat (4) @(negedge clk);
      word = {uio_out, uo_out};
      recovered[k] = word[8];
      ui_in[5] = 1; repeat (4) @(negedge clk);
      ui_in[5] = 0; repeat (2) @(negedge clk);
    end
    ui_in[4] = 0;

    mask = (32'b1 << NSAMP) - 32'b1;
    if ((recovered & mask) !== (EXP & mask)) begin
      errors = errors + 1;
      $display("TB_RESULT FAIL: recovered=0x%04X expected=0x%04X (nsamp=%0d)",
               recovered, EXP, NSAMP);
    end else
      $display("TB_RESULT PASS: SRAM full-width loopback recovered=0x%04X == emitted (nsamp=%0d)",
               recovered, NSAMP);
    $finish;
  end

  initial begin #4000000; $display("TB_RESULT FAIL: timeout"); $finish; end
endmodule
