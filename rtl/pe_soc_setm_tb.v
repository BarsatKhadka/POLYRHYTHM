// pe_soc_setm_tb.v -- A2 atomic multi-pin (SETM). Proves three things on the real
// integrated SoC (sequencer + widened PIFO + masked-write fire path):
//   1. ATOMIC DRIVE: one SETM drives all its masked pins on the SAME clock edge --
//      uo_out[3:0] steps straight 0x0 -> 0xA, never a partial (0x8/0x2/...) that a
//      per-pin SET chain would show.
//   2. HIZ RELEASE: a SETM with mode=HIZ clears exactly the masked uio_oe bits.
//   3. LATER-WINS: two same-fire-time SETMs with overlapping masks -> the overlap
//      pin takes the later-issued value.
//   iverilog -g2012 -DSIM rtl/pe_soc_setm_tb.v src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v
`timescale 1ns/1ps
module setm_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, errors = 0;

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  // Program (one word per instruction):
  //  LOAD 0x000A           acc = 0b1010  (pin1,pin3 high)
  //  SETM 0x000F DRIVE     t=0  : pins[3:0] <- 1010 atomically
  //  SETM 0x0100 HIZ       t=0  : release pin8 (uio0) -> uio_oe[0]=0
  //  SET  p7 Low [200]     advance the time cursor to 200 (pin7 already 0)
  //  LOAD 0x0003           acc = 0b0011
  //  SETM 0x0003 DRIVE     t=200: pin0<-1, pin1<-1 (issued first)
  //  LOAD 0x0000           acc = 0
  //  SETM 0x0002 DRIVE     t=200: pin1<-0 (issued LATER -> wins the pin1 overlap)
  //  LOAD 0                filler
  reg [31:0] prog [0:8];
  initial begin
    prog[0] = 32'h0000000A;
    prog[1] = 32'h7000000F;
    prog[2] = 32'h70020100;
    prog[3] = 32'h170000C8;  // SET p7, Low, delay 0x00C8 = 200
    prog[4] = 32'h00000003;
    prog[5] = 32'h70000003;
    prog[6] = 32'h00000000;
    prog[7] = 32'h70000002;
    prog[8] = 32'h68010000;  // WAITPIN p8 (uio_in[0]=0, held) wait-HIGH -> halts after one pass
  end

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  // observe the low-nibble pin bus every cycle once running
  reg [3:0] prev_nib, nib;
  reg       seen_nonzero, atomic_ok, drive_ok, hiz_ok;
  initial begin seen_nonzero = 0; atomic_ok = 0; drive_ok = 0; hiz_ok = 0; prev_nib = 0; end
  always @(posedge clk) if (dut.started) begin
    nib = uo_out[3:0];
    // (1) atomicity: the FIRST time the nibble leaves 0x0 it must already be the
    // full 0xA -- never a partial intermediate. A non-atomic per-pin walk would
    // make the first nonzero value a strict subset (0x2 or 0x8).
    if (!seen_nonzero && nib != 4'h0) begin
      seen_nonzero <= 1;
      if (nib == 4'hA) atomic_ok <= 1; else errors <= errors + 1;
    end
    // (1b) the drive value itself, sampled while in the t=0..200 window
    if (dut.tb == 32'd100) begin
      if (uo_out[3:0] == 4'hA) drive_ok <= 1; else errors <= errors + 1;
      // (2) HIZ release: pin8's oe cleared, the rest still driven
      if (uio_oe == 8'hFE) hiz_ok <= 1; else errors <= errors + 1;
    end
    prev_nib <= nib;
  end

  initial begin
    ui_in = 8'b0; ui_in[2] = 1; rst_n = 0; repeat (4) @(negedge clk); rst_n = 1;
    ui_in[2] = 0;
    for (wi = 0; wi < 9; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);
    ui_in[3] = 1;                      // run
    repeat (500) @(negedge clk);       // run well past t=200
    // (3) later-wins: final pin0=1 (sole writer), pin1=0 (later SETM wins overlap),
    // pin2=0, pin3=1 (untouched since t=0) -> uo_out[3:0] == 0b1001 = 0x9
    if (uo_out[3:0] !== 4'h9) begin
      errors = errors + 1;
      $display("  later-wins FAIL: uo_out[3:0]=%h (expected 9)", uo_out[3:0]);
    end
    if (errors == 0 && atomic_ok && drive_ok && hiz_ok)
      $display("TB_RESULT PASS: SETM atomic (0x0->0xA one edge), HIZ release (uio_oe=0xFE), later-wins (pin1=0 -> 0x9)");
    else
      $display("TB_RESULT FAIL: errors=%0d atomic=%b drive=%b hiz=%b final=%h",
               errors, atomic_ok, drive_ok, hiz_ok, uo_out[3:0]);
    $finish;
  end
endmodule
