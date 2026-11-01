// pe_soc_a11_tb.v -- A11 read-while-drive / contention detection. The chip drives a
// bidirectional pin (pin8 = uio0) HIGH; an external device on that shared line either
// agrees (no contention) or pulls it LOW (open-drain arbitration loss / short). The
// sticky `contention` flag must set in the loss case and stay clear otherwise.
//   iverilog -g2012 -DSIM rtl/pe_soc_a11_tb.v src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v
`timescale 1ns/1ps
module a11_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, errors = 0;

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  // program: SET pin8 (uio0) High, then spin (SETC c0,1 ; BRNZ c0,->1)
  reg [31:0] prog [0:2];
  initial begin
    prog[0] = 32'h1801000A;  // SET pin8 High, delay 10
    prog[1] = 32'h30000001;  // SETC c0,1
    prog[2] = 32'h40000001;  // BRNZ c0,->1 (spin)
  end

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  task load_and_run(input ext_pull_low); begin
    rst_n = 0; ui_in = 8'b0; ui_in[2] = 1;
    // external device on the shared line: agrees (high) or pulls low
    uio_in = ext_pull_low ? 8'h00 : 8'h01;
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < 3; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);
    ui_in[3] = 1;                      // run -> drives pin8 high
    repeat (40) @(negedge clk);
  end endtask

  initial begin
    // case 1: external device pulls the shared line LOW while we drive high -> contention
    load_and_run(1'b1);
    if (dut.contention !== 1'b1) begin errors = errors + 1; $display("  FAIL: contention not raised on arbitration loss"); end

    // case 2: external device agrees (line high) -> no contention
    load_and_run(1'b0);
    if (dut.contention !== 1'b0) begin errors = errors + 1; $display("  FAIL: false contention when line agrees (contention=%b)", dut.contention); end

    if (errors == 0)
      $display("TB_RESULT PASS: A11 read-while-drive -- contention flag sets on a pulled-low shared line (arbitration loss), stays clear when the line agrees");
    else
      $display("TB_RESULT FAIL: errors=%0d", errors);
    $finish;
  end
endmodule
