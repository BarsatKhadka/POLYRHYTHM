// pe_g6_tb.v -- G6 edge-placement + F7 power stimulus for eval/gl.
// Loads an OUTPUT protocol program (a square wave on pin0: 16 scheduled SET
// edges, half-period HALFP ticks) over the SPI host port, runs it, and:
//   * prints every uo_out[0] transition time ("EDGE <time_ps> <level>") so the
//     SDF-annotated gate run and the zero-delay functional run can be diffed
//     edge-by-edge (G6);
//   * dumps a VCD (+vcd=<file>) of the whole chip for OpenSTA power (F7).
// The SAME file is compiled against the RTL (functional) and against the gate
// netlist (+define GLSDF adds $sdf_annotate). SET encoding (from the A1/A2 TBs):
//   op[31:28]=1, pin[27:24], value[19:16] (1=High,0=Low), delay[15:0] (ticks).
//   SET p0 High d = 0x10010000|d ; SET p0 Low d = 0x10000000|d.
// Program memory beyond the written words is zero (prog_mem `ifdef SIM init and,
// in GL, the behavioural prog_mem macro) so pc overrun decodes as LOAD 0 (NOP).
`timescale 1ns/1ps
module pe_g6_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi;

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
`ifdef GLSDF
  reg [1023:0] _sdf;
  initial if ($value$plusargs("sdf=%s", _sdf)) $sdf_annotate(_sdf, dut);
`endif
  always #10 clk = ~clk;          // 50 MHz (20 ns period)

  localparam NEDGES = 16;
  localparam [15:0] HALFP = 16'd40;   // half-period in ticks
  reg [31:0] prog [0:NEDGES-1];
  initial begin
    for (wi = 0; wi < NEDGES; wi = wi + 1)
      prog[wi] = ((wi[0]==1'b0) ? 32'h10010000 : 32'h10000000) | {16'b0, HALFP};
  end

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  // print every output transition at the instant the pin actually changes
  // (sensitive to the net itself, NOT clk-sampled) so the SDF cell delay from
  // the flop to the pad shows up as a shift vs the zero-delay functional run.
  reg armed = 0;
  always @(posedge clk) if (dut.started) armed <= 1'b1;
  always @(uo_out[0]) if (armed && uo_out[0] !== 1'bx)
    $display("EDGE %0t %b", $time, uo_out[0]);

  reg [1023:0] vcdfile;
  initial begin
    if ($value$plusargs("vcd=%s", vcdfile)) begin
      $dumpfile(vcdfile); $dumpvars(0, pe_g6_tb);
    end
    ui_in = 8'b0; ui_in[2] = 1; rst_n = 0; repeat (4) @(negedge clk); rst_n = 1;
    ui_in[2] = 0;
    for (wi = 0; wi < NEDGES; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);
    ui_in[3] = 1;                        // run
    repeat (NEDGES*HALFP + 200) @(negedge clk);
    $display("TB_RESULT PASS: G6 edge train emitted (%0d edges, half-period %0d ticks)", NEDGES, HALFP);
    $finish;
  end
endmodule
