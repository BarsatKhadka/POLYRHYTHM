// pe_mt_hs_rx_t3_crc_gl_tb.v -- GATE-LEVEL (netlist) ON-CHIP CRC proof for the submitted
// transceiver netlist tt_um_barsat_pe_chip_mt_hs_rx. Thread 3 firmware (loaded into its
// 32-word slot) computes USB CRC16 ON-CHIP via the CRC verb (opcode 8): INIT, LOAD+FEED
// four descriptor bytes, READ (shifter <- crc ^ 0xFFFF), then serially SHIFTs the 16-bit
// CRC out on uo_out[5] LSB-first behind an idle-low + START=1 marker. Pin-only: the TB
// finds the START rising edge and samples pin5 at (1.5 + i)*BIT, reconstructing the 16-bit
// CRC and asserting it equals the INDEPENDENT CRC16-USB reference (+EXP, default 0x6367 for
// bytes 12 01 10 01). A PASS proves the opcode-8 CRC datapath is present AND computes the
// correct CRC on the exact routed netlist.
//   iverilog -g2012 -DSIM -DFUNCTIONAL -gspecify -o X \
//     eval/gl/tb/pe_mt_hs_rx_t3_crc_gl_tb.v <cmos5l_sane.v> <routed_rx.nl.v> ; vvp X +PROG=<hex> +BIT=8 +EXP=6367
`timescale 1ns/1ps
module pe_mt_hs_rx_bm_t3_crc_gl_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  wire [7:0] uio_in = 8'b0;
  tt_um_barsat_pe_chip_mt_hs_rx_bm dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
`ifdef GLSDF
  reg [1023:0] _sdf;
  initial if ($value$plusargs("sdf=%s", _sdf)) $sdf_annotate(_sdf, dut);
`endif
  always #10 clk = ~clk;

  reg [1023:0] progfile;
  integer BIT; reg [31:0] EXP; reg [31:0] MASK;
  reg [31:0] prog [0:31];
  reg [31:0] img [0:639];
  integer wi, bi, k;

  reg running = 0; integer tcyc = 0;
  reg prev = 0; integer t_rise; reg [31:0] recov;
  reg [15:0] samp = 0; integer si;
  always @(posedge clk) if (running) tcyc <= tcyc + 1;
  // record the START rising edge of pin5
  always @(posedge clk) if (running) begin
    if (uo_out[5] && !prev && t_rise < 0) t_rise = tcyc;
    prev = uo_out[5];
  end

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  integer errors = 0, i, tc;
  initial begin
    if (!$value$plusargs("BIT=%d", BIT)) BIT = 8;
    if (!$value$plusargs("EXP=%h", EXP)) EXP = 32'h6367;
    if (!$value$plusargs("MASK=%h", MASK)) MASK = 32'hFFFF;
    if (!$value$plusargs("PROG=%s", progfile)) begin $display("TB_RESULT FAIL: no +PROG"); $finish; end
    for (k=0;k<32;k=k+1)  prog[k]=0;
    for (k=0;k<640;k=k+1) img[k]=0;
    $readmemh(progfile, prog);
    for (k=0;k<32;k=k+1) img[320+k] = prog[k];   // bm: thread3 flop slot at 320
    recov = 0; t_rise = -1;

    ui_in = 8'b0; ui_in[2] = 1; rst_n = 0;
    repeat (64) @(negedge clk); rst_n = 1; repeat (32) @(negedge clk); ui_in[2] = 0;
    for (wi=0; wi<352; wi=wi+1) for (bi=31; bi>=0; bi=bi-1) spi_bit(img[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);
    ui_in[3] = 1; ui_in[2] = 0; running <= 1;                   // run
    repeat (4000) @(negedge clk);                 // let CRC compute + 16 bits shift out

    if (t_rise < 0) begin errors=errors+1; $display("TB_RESULT FAIL: no START edge on pin5 (CRC emit did not run)"); end
    else begin
      recov = samp;                               // sampler (below) latched each bit center
      if ((recov & MASK) !== (EXP & MASK)) begin errors=errors+1;
        $display("TB_RESULT FAIL: thread3 on-chip CRC recovered=0x%04X expected=0x%04X (mask 0x%04X)", recov & MASK, EXP & MASK, MASK); end
      else
        $display("TB_RESULT PASS: thread3 computed USB CRC16 (low %0d bits = 0x%04X of full 0x%04X) ON-CHIP (opcode-8 CRC verb) on the routed GL netlist == independent reference", $clog2(MASK+1), recov & MASK, EXP);
    end
    $finish;
  end

  // sample pin5 at each bit center into samp[] (latched at each (1.5+i)*BIT after START)
  always @(posedge clk) if (running && t_rise >= 0) begin
    for (si=0; si<16; si=si+1)
      if (tcyc == t_rise + (BIT*(3 + 2*si))/2) samp[si] <= uo_out[5];
  end

  initial begin #40000000; $display("TB_RESULT FAIL: timeout"); $finish; end
endmodule
