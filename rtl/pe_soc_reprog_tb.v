// pe_soc_reprog_tb.v -- REPROGRAMMABILITY at the chip level (STANDARD.md §1/§4):
// the SAME silicon, with no RTL change, is loaded with one firmware then STOPPED,
// RELOADED with a different firmware, and RUN again -- and the emitted protocol
// output follows the program each time. Two UART bytes (0x55 then 0xA5) through one
// chip. iverilog runs this cleanly across two load/run cycles (unlike cocotb+iverilog
// multi-test). Build: iverilog -g2012 -DSIM rtl/pe_soc_reprog_tb.v src/pe_soc.v \
//   src/sequencer.v src/pifo.v src/prog_mem_flop.v
`timescale 1ns/1ps
module reprog_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  reg [7:0] rx; integer k;

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));

  always #10 clk = ~clk;   // 50 MHz

  reg [31:0] prog [0:5];

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  integer wi, bi;
  task load_and_run(input [7:0] b, output [7:0] result); begin
    rx = 0;
    prog[0] = {24'd0, b};                 // LOAD <byte>  -- the only word that changes
    prog[1] = 32'h30000007; prog[2] = 32'h100001B2; prog[3] = 32'h200001B2;
    prog[4] = 32'h40000003; prog[5] = 32'h100101B2;
    ui_in = 8'b0; ui_in[2] = 1;           // load mode, cs high
    rst_n = 0; repeat (4) @(negedge clk); rst_n = 1;  // reset: load_addr -> 0
    ui_in[2] = 0;                         // cs low: start loading
    for (wi = 0; wi < 6; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1;                         // done loading
    repeat (4) @(negedge clk);
    ui_in[3] = 1;                         // run
    repeat (7000) @(negedge clk);
    result = rx;
    ui_in[3] = 0;                         // stop (seq_clear) before next reload
  end endtask

  // independent receiver: sample uo_out[0] at the 8 bit-centres while running
  always @(posedge clk)
    if (dut.started)
      for (k = 0; k < 8; k = k + 1)
        if (dut.tb == (434*(k+1) + 217)) rx[k] <= uo_out[0];

  reg [7:0] r1, r2;
  initial begin
    load_and_run(8'h55, r1);
    load_and_run(8'hA5, r2);
    if (r1 === 8'h55 && r2 === 8'hA5)
      $display("TB_RESULT PASS: reprogrammable -- one chip emitted 0x%02h then 0x%02h from different firmware (no RTL change)", r1, r2);
    else
      $display("TB_RESULT FAIL: got 0x%02h then 0x%02h", r1, r2);
    $finish;
  end
endmodule
