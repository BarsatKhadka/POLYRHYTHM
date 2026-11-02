// soc_extra_tb.v -- targeted oracle for the E16 sweep: tightens two whole-chip
// checks the committed TBs leave loose, on the real integrated SoC.
//
//   Phase A  TELEMETRY (exact high-water): queue exactly 6 far-future SAMPLE
//     appointments so the appointment-queue occupancy is a KNOWN 6, let them all
//     fire, then read the A13 status word and assert q_hiwater == 6 EXACTLY. The
//     committed a13_tb only asserts ">=3", so q_occ-accounting mutants (ins_ok
//     AND->OR, occ +/- flips) survive it; the exact check kills them.
//
//   Phase B  RX-FIFO OVERFLOW boundary: fire 17 SAMPLE appointments into the
//     16-deep RX FIFO and assert the sticky rx_overflow flag sets. Exercises the
//     rx_full (count>=16) boundary that the other TBs (<=9 samples) never reach.
//
// RTL oracle (reads only via the host status port, so it is black-box).
//   iverilog -g2012 -DSIM formal/mutation_sweep/soc_extra_tb.v \
//     src/sequencer.v src/pifo.v src/pe_soc.v src/prog_mem_flop.v
`timescale 1ns/1ps
module soc_extra_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, errors = 0;
  reg [31:0] prog [0:63];
  integer PROGN, k;
  reg [7:0] status;

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  task load_and_run(input integer ncyc); begin
    ui_in = 8'b0; ui_in[2] = 1;
    rst_n = 0; repeat (4) @(negedge clk); rst_n = 1;
    ui_in[2] = 0;
    for (wi = 0; wi < PROGN; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);
    ui_in[3] = 1; repeat (ncyc) @(negedge clk);
  end endtask

  // read the A13 status word: run stays 1, read-enable (ui_in[4]) + status-select (ui_in[7])
  task read_status(output [7:0] s); begin
    ui_in[4] = 1; ui_in[7] = 1; repeat (4) @(negedge clk);
    s = uo_out;
    ui_in[4] = 0; ui_in[7] = 0;
  end endtask

  initial begin
    // ===================== Phase A: exact telemetry high-water ==============
    // 6 SAMPLE appointments: the FIRST keyed far enough out (200) that all 6 are
    // queued before any fires (peak occupancy = exactly 6), then keys 210..250 so
    // they all fire during the run. Read AFTER the fires and assert q_hiwater == 6
    // EXACTLY -- this pins both the fill (+ins) and drain (-fire) accounting, so
    // ins_ok AND->OR and the occ +/- flips (incl. the fire term) are all killed.
    prog[0] = 32'h000000C8;         // LOAD 200
    prog[1] = 32'h70100040;         // SAMPLE  (key 200)
    for (k = 1; k < 6; k = k + 1) begin
      prog[2*k]   = 32'h0000000A;   // LOAD 10
      prog[2*k+1] = 32'h70100040;   // SAMPLE  (keys 210,220,230,240,250)
    end
    prog[12] = 32'h30000001;        // SETC c0,1
    prog[13] = 32'h4000000C;        // BRNZ c0,->12  spin
    PROGN = 14;
    load_and_run(360);              // all 6 queued (peak 6) then all fired
    read_status(status);
    if (status[7:3] !== 5'd6) begin
      errors = errors + 1;
      $display("  FAIL A telemetry: q_hiwater=%0d (expected exactly 6)", status[7:3]);
    end
    ui_in[3] = 0; repeat (4) @(negedge clk);

    // ===================== Phase B: RX-FIFO overflow boundary ===============
    // 17 SAMPLEs at near keys (10,20,..,170) all fire -> 17 pushes into a 16-deep
    // FIFO -> sticky rx_overflow must set.
    for (k = 0; k < 17; k = k + 1) begin
      prog[2*k]   = 32'h0000000A;   // LOAD 10
      prog[2*k+1] = 32'h70100040;   // SAMPLE mask 0x40
    end
    prog[34] = 32'h30000001;        // SETC c0,1
    prog[35] = 32'h40000022;        // BRNZ c0,->34 spin
    PROGN = 36;
    load_and_run(500);              // let all 17 fire
    read_status(status);
    if (status[1] !== 1'b1) begin
      errors = errors + 1;
      $display("  FAIL B rx_overflow: flag=%b (expected 1 after 17 samples into a 16-deep FIFO)", status[1]);
    end

    if (errors == 0)
      $display("TB_RESULT PASS: soc extra -- exact q_hiwater=6, rx_overflow set on the 17th sample");
    else
      $display("TB_RESULT FAIL: soc extra errors=%0d", errors);
    $finish;
  end
endmodule
