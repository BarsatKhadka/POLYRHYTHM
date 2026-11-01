// pe_soc_wrap_tb.v -- A1 wrap-safe time: prove an appointment scheduled BEYOND the old
// 16-bit horizon fires at its true time. Program drives pin0 high, then low at tb=65535,
// then high again at tb=67535 (> 2^16). With the old 16-bit tb the counter would wrap at
// 65536 and never reach 67535; with the 32-bit tb + serial-number fire it fires correctly.
//   iverilog -g2012 -DSIM rtl/pe_soc_wrap_tb.v src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v
`timescale 1ns/1ps
module wrap_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, errors = 0;

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  // SET pin0 High (delay 65535) ; SET pin0 Low (delay 2000) ; SET pin0 High (delay 10)
  // appt keys: 0 (H), 65535 (L), 67535 (H)  -- the last is past 2^16.
  reg [31:0] prog [0:3];
  initial begin
    prog[0] = 32'h1001FFFF;  // SET p0 High, operand 0xFFFF=65535
    prog[1] = 32'h100007D0;  // SET p0 Low,  operand 0x07D0=2000
    prog[2] = 32'h1001000A;  // SET p0 High, operand 0x000A=10
    prog[3] = 32'h00000000;  // LOAD 0 (harmless filler for pc beyond the program)
  end

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  // sample pin0 at three milestones using the internal 32-bit time base
  reg got60000, got66000, got68000;
  always @(posedge clk) if (dut.started) begin
    if (dut.tb == 32'd60000) begin got60000<=1; if (uo_out[0]!==1'b1) errors<=errors+1; end // after appt1 H
    if (dut.tb == 32'd66000) begin got66000<=1; if (uo_out[0]!==1'b0) errors<=errors+1; end // after appt2 L (tb 65535)
    if (dut.tb == 32'd68000) begin got68000<=1; if (uo_out[0]!==1'b1) errors<=errors+1; end // after appt3 H (tb 67535 > 2^16)
  end

  initial begin
    got60000=0; got66000=0; got68000=0;
    ui_in = 8'b0; ui_in[2] = 1; rst_n = 0; repeat (4) @(negedge clk); rst_n = 1;
    ui_in[2] = 0;
    for (wi = 0; wi < 4; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);
    ui_in[3] = 1;                     // run
    repeat (69000) @(negedge clk);    // run past tb = 67535 (> 65536)
    if (errors == 0 && got60000 && got66000 && got68000)
      $display("TB_RESULT PASS: wrap-safe -- appointment at tb=67535 (> 2^16) fired correctly (pin0 H@0, L@65535, H@67535)");
    else
      $display("TB_RESULT FAIL: errors=%0d milestones(%b%b%b) pin0=%b", errors, got60000, got66000, got68000, uo_out[0]);
    $finish;
  end
endmodule
