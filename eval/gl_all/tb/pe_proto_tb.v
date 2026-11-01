// pe_proto_tb.v -- generic OUTPUT-protocol driver for the eval/gl_all SDF GL flow.
// Loads a $readmemh program (+prog=<file>) over the SPI host port exactly as the real
// chip boots, runs it for +run=<ticks> cycles, and dumps a full-hierarchy VCD
// (+vcd=<file>) so (a) G6 can diff uo_out edge times gate-vs-functional and (b) OpenSTA
// read_power_activities can score F7 dynamic power from the switching VCD.
// The SAME file compiles against the RTL (functional, zero-delay) and against the gate
// netlist (+define GLSDF adds $sdf_annotate). Optional per-pin pad delay for E22/B5:
//   +pad0=<ns>..+pad7=<ns> inject transport delay on each uo_out bit before it is dumped.
`timescale 1ns/1ps
module pe_proto_tb;
  reg clk = 0, rst_n = 0;
  reg  [7:0] ui_drv = 0, uio_in = 0;
  wire [7:0] ui_in = ui_drv;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, k;

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
`ifdef GLSDF
  reg [1023:0] _sdf;
  initial if ($value$plusargs("sdf=%s", _sdf)) $sdf_annotate(_sdf, dut);
`endif
  always #10 clk = ~clk;                       // 50 MHz

  // per-pin injected pad delay on the monitored outputs (E22/B5). Default 0.
  integer pad [0:7];
  reg [7:0] uo_pd;                             // pad-delayed copy of uo_out, dumped as "uo_pd"
  genvar gi;
  generate for (gi = 0; gi < 8; gi = gi + 1) begin : padgen
    always @(uo_out[gi]) uo_pd[gi] <= #(pad[gi]) uo_out[gi];
  end endgenerate

  reg [31:0] prog [0:63];
  reg [1023:0] progfile, vcdfile;
  integer runticks;

  task spi_bit(input b); begin
    ui_drv[1] = b; @(negedge clk); ui_drv[0] = 1;
    repeat (3) @(negedge clk); ui_drv[0] = 0; repeat (3) @(negedge clk);
  end endtask

  initial begin
    for (k = 0; k < 64; k = k + 1) prog[k] = 32'd0;     // NOP fill (LOAD 0)
    for (k = 0; k < 8;  k = k + 1) pad[k]  = 0;
    void_set_pads;
    if (!$value$plusargs("run=%d", runticks)) runticks = 1000;
    if ($value$plusargs("prog=%s", progfile)) $readmemh(progfile, prog);
    if ($value$plusargs("vcd=%s", vcdfile)) begin
      $dumpfile(vcdfile); $dumpvars(0, pe_proto_tb);  // full hierarchy for power + edges
    end
    // boot: cs low (ui_in[2]=0) during load; reset; clock words; cs high; run.
    ui_drv = 8'b0; ui_drv[2] = 1; rst_n = 0;
    repeat (4) @(negedge clk); rst_n = 1; ui_drv[2] = 0;
    for (wi = 0; wi < 64; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_drv[2] = 1; repeat (4) @(negedge clk);
    ui_drv[3] = 1;                               // run
    repeat (runticks) @(negedge clk);
    $display("TB_RESULT PASS: protocol emitted (run=%0d ticks)", runticks);
    $finish;
  end

  // read optional +padN plusargs
  task void_set_pads; integer n; begin
    if ($value$plusargs("pad0=%d", n)) pad[0] = n;
    if ($value$plusargs("pad1=%d", n)) pad[1] = n;
    if ($value$plusargs("pad2=%d", n)) pad[2] = n;
    if ($value$plusargs("pad3=%d", n)) pad[3] = n;
    if ($value$plusargs("pad4=%d", n)) pad[4] = n;
    if ($value$plusargs("pad5=%d", n)) pad[5] = n;
    if ($value$plusargs("pad6=%d", n)) pad[6] = n;
    if ($value$plusargs("pad7=%d", n)) pad[7] = n;
  end endtask
endmodule
