// pe_soc_a13_tb.v -- A13 telemetry read-back. Run a program that queues several
// appointments (so the appointment-queue occupancy climbs), then read the status
// word out over the host port (ui_in[4]=read-enable + ui_in[6]=status-select):
// uo_out = {q_hiwater[4:0], contention, rx_overflow, late}. Assert the high-water
// mark reflects the real occupancy and the flags read back.
//   iverilog -g2012 -DSIM rtl/pe_soc_a13_tb.v src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v
`timescale 1ns/1ps
module a13_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, errors = 0, k;

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  // 6 SETs on pin0 with a large (500-tick) delay each, so all six are issued into
  // the queue long before the time base reaches the later fire-times -> occupancy
  // climbs to ~5-6. Then spin.
  reg [31:0] prog [0:9];
  initial begin
    prog[0] = 32'h00000000;                 // LOAD 0
    prog[1] = 32'h100101F4;                  // SET p0 High, delay 500
    prog[2] = 32'h100001F4;                  // SET p0 Low,  delay 500
    prog[3] = 32'h100101F4;
    prog[4] = 32'h100001F4;
    prog[5] = 32'h100101F4;
    prog[6] = 32'h100001F4;
    prog[7] = 32'h30000001;                  // SETC c0,1
    prog[8] = 32'h40000007;                  // BRNZ c0,->7 (spin)
    prog[9] = 32'h00000000;
  end

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  reg [7:0] status;
  initial begin
    rst_n = 0; ui_in = 8'b0; ui_in[2] = 1;
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < 10; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);
    ui_in[3] = 1;                            // run -- queue fills as the 6 SETs issue
    repeat (60) @(negedge clk);              // let occupancy peak (before tb hits 500)
    // read the telemetry status word: run stays 1, read-enable + status-select
    ui_in[4] = 1; ui_in[7] = 1; repeat (4) @(negedge clk);
    status = uo_out;
    // uo_out = {q_hiwater[4:0], contention, rx_overflow, late}
    if (status[7:3] < 5'd3) begin errors=errors+1; $display("  FAIL: q_hiwater=%0d (expected >=3)", status[7:3]); end
    if (status[1] !== 1'b0)  begin errors=errors+1; $display("  FAIL: rx_overflow set unexpectedly"); end
    if (status[0] !== 1'b0)  begin errors=errors+1; $display("  FAIL: late set unexpectedly"); end
    if (errors == 0)
      $display("TB_RESULT PASS: A13 telemetry -- status read back over host port: q_hiwater=%0d contention=%b rx_overflow=%b late=%b", status[7:3], status[2], status[1], status[0]);
    else
      $display("TB_RESULT FAIL: errors=%0d status=0x%02X", errors, status);
    $finish;
  end
endmodule
