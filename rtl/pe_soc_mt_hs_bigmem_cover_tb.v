// pe_soc_mt_hs_bigmem_cover_tb.v -- coverage of the GROWN-MEMORY zero-jitter
// head-sort SoC (src/pe_soc_mt_hs_bigmem.v, 50 words/thread). Same checks as
// rtl/pe_soc_mt_hs_cover_tb.v (reset, per-thread ownership confinement, high-index
// confinement, four-thread zero-jitter exact-tick stream) but with the 64-word
// per-thread stride (thread base = 64*t, 256-word image), PLUS an explicit
// BEYOND-WORD-31 reachability test that PROVES the grown upper half is addressable
// (a SET that drives the owned pin lives at word index 40 -- impossible in the
// 32-word mt_hs).
//   iverilog -g2012 rtl/pe_soc_mt_hs_bigmem_cover_tb.v src/pe_soc_mt_hs_bigmem.v \
//            src/sequencer.v src/prog_mem_flop.v eval/headsort/pifo_headsort.v
`timescale 1ns/1ps
module mt_hs_bigmem_cover_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, j, errors = 0;

  tt_um_barsat_pe_chip_mt_hs_bigmem dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  localparam integer NW = 256;              // 4 threads * 64 words
  reg [31:0] img [0:NW-1];
  function [31:0] setp(input [3:0] p, input [1:0] v, input [15:0] d);
    setp = (1<<28)|(p<<24)|(v<<16)|d; endfunction
  function [31:0] loadw(input [15:0] val); loadw = (0<<28)|val; endfunction
  function [31:0] setm(input [15:0] mask, input [1:0] mode); setm = (7<<28)|(mode<<16)|mask; endfunction
  function [7:0] ownlow(input [1:0] t);
    case (t) 2'd0: ownlow=8'h01; 2'd1: ownlow=8'h06; 2'd2: ownlow=8'h18; default: ownlow=8'hE0; endcase
  endfunction

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask
  task load_and_run(input integer ncyc); begin
    rst_n = 0; ui_in = 8'b0; ui_in[2] = 1;
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < NW; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(img[wi][bi]);
    ui_in[2] = 0; repeat (4) @(negedge clk);
    ui_in[3] = 1; repeat (ncyc) @(negedge clk);
  end endtask
  task clr_img; begin for (j=0;j<NW;j=j+1) img[j]=32'h0; end endtask
  task spin_at(input integer base, input integer idx); begin
    img[base+idx]   = 32'h30000001;
    img[base+idx+1] = (4<<28) | idx[15:0];
  end endtask

  reg late_ever = 0;
  always @(posedge clk) if (dut.late) late_ever = 1;
  task test_reset; begin
    rst_n = 0; ui_in = 8'b0; ui_in[2] = 1;
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    @(negedge clk);
    if (dut.started !== 1'b0) begin errors=errors+1;
      $display("  RESET FAIL dut.started=%b after rst_n", dut.started); end
    if (dut.uio_oe !== 8'hFF) begin errors=errors+1;
      $display("  RESET FAIL dut.uio_oe=%02h after rst_n (exp FF)", dut.uio_oe); end
  end endtask

  integer g;
  task test_own; begin
    for (g = 0; g < 4; g = g + 1) begin
      clr_img;
      img[64*g+0] = loadw(16'hFFFF);
      img[64*g+1] = setm(16'hFFFF, 2'b00);
      spin_at(64*g, 2);
      load_and_run(240);
      if (uo_out !== ownlow(g)) begin errors=errors+1;
        $display("  OWN FAIL t%0d uo_out=%02h exp %02h", g, uo_out, ownlow(g)); end
      if (uio_out !== 8'h00) begin errors=errors+1;
        $display("  OWN FAIL t%0d uio_out=%02h exp 00", g, uio_out); end
      if (uio_oe !== 8'hFF) begin errors=errors+1;
        $display("  OWN FAIL t%0d uio_oe=%02h exp FF", g, uio_oe); end
    end
  end endtask

  task test_highidx; begin
    clr_img;
    img[0]   = setp(4'd8,  2'd1, 16'd0); spin_at(0, 1);
    img[64]  = setp(4'd9,  2'd1, 16'd0); spin_at(64, 1);
    img[128] = setp(4'd11, 2'd1, 16'd0); spin_at(128, 1);
    img[192] = setp(4'd13, 2'd1, 16'd0); spin_at(192, 1);
    load_and_run(240);
    if (uo_out !== 8'h00) begin errors=errors+1;
      $display("  HIGHIDX FAIL uo_out=%02h exp 00", uo_out); end
    if (uio_out !== 8'h00) begin errors=errors+1;
      $display("  HIGHIDX FAIL uio_out=%02h exp 00", uio_out); end
  end endtask

  integer rise0=-1, rise1=-1, rise3=-1, rise5=-1;
  reg late_steady = 0;
  always @(posedge clk) if (dut.started) begin
    if (uo_out[0] && rise0<0) rise0 = dut.tb;
    if (uo_out[1] && rise1<0) rise1 = dut.tb;
    if (uo_out[3] && rise3<0) rise3 = dut.tb;
    if (uo_out[5] && rise5<0) rise5 = dut.tb;
    if (dut.overdue && dut.head_key != 32'b0) late_steady <= 1'b1;
  end
  task test_stream; begin
    clr_img;
    img[0]   = setp(4'd0,2'd0,16'd50); img[1]   = setp(4'd0,2'd1,16'd4); spin_at(0,2);
    img[64]  = setp(4'd1,2'd0,16'd60); img[65]  = setp(4'd1,2'd1,16'd4); spin_at(64,2);
    img[128] = setp(4'd3,2'd0,16'd70); img[129] = setp(4'd3,2'd1,16'd4); spin_at(128,2);
    img[192] = setp(4'd5,2'd0,16'd80); img[193] = setp(4'd5,2'd1,16'd4); spin_at(192,2);
    rise0=-1; rise1=-1; rise3=-1; rise5=-1; late_steady=0;
    load_and_run(300);
    if (rise0 !== 51) begin errors=errors+1; $display("  STREAM FAIL pin0 rose @%0d exp 51 (t0)", rise0); end
    if (rise1 !== 61) begin errors=errors+1; $display("  STREAM FAIL pin1 rose @%0d exp 61 (t1)", rise1); end
    if (rise3 !== 71) begin errors=errors+1; $display("  STREAM FAIL pin3 rose @%0d exp 71 (t2)", rise3); end
    if (rise5 !== 81) begin errors=errors+1; $display("  STREAM FAIL pin5 rose @%0d exp 81 (t3)", rise5); end
    if (late_steady) begin errors=errors+1; $display("  STREAM FAIL steady-state overdue"); end
    if (uio_oe !== 8'hFF) begin errors=errors+1; $display("  STREAM FAIL uio_oe=%02h exp FF", uio_oe); end
    if (uio_out !== 8'h00) begin errors=errors+1; $display("  STREAM FAIL uio_out=%02h exp 00", uio_out); end
  end endtask

  // BEYOND-WORD-31 reachability: thread0 program spans words 0..41, with the SET
  // that drives owned pin0 living at WORD INDEX 40 (> 31). It is only reachable if
  // the per-thread PC/address really addresses the grown upper half.
  integer rose_hi = -1;
  always @(posedge clk) if (dut.started && uo_out[0] && rose_hi<0) rose_hi = dut.tb;
  task test_beyond31; begin
    clr_img;
    // words 0..39: LOAD (op0) advances the PC without queuing any appointment, so
    // the PC must walk the grown memory forward to word 40 with zero FIFO pressure.
    for (j = 0; j < 40; j = j + 1) img[j] = loadw(16'd0);
    img[40] = setp(4'd0, 2'd1, 16'd5);   // drive owned pin0 HIGH (the real emit)
    spin_at(0, 41);
    rose_hi = -1;
    load_and_run(240);
    if (rose_hi < 0) begin errors=errors+1;
      $display("  BEYOND31 FAIL pin0 never rose -- word 40 unreachable (grown memory not addressed)"); end
    else if (uo_out !== 8'h01) begin errors=errors+1;
      $display("  BEYOND31 FAIL final uo_out=%02h exp 01", uo_out); end
    else
      $display("  BEYOND31 OK: SET at word index 40 reached, pin0 rose @tb=%0d (grown upper half addressable)", rose_hi);
  end endtask

  initial begin
    test_reset;
    test_own;
    test_highidx;
    test_stream;
    test_beyond31;
    if (!late_ever) begin errors=errors+1;
      $display("  LATE FAIL dut.late never latched across cold starts"); end
    if (errors == 0)
      $display("TB_RESULT PASS: mt_hs_bigmem (50 words/thread) -- reset, ownership confinement, high-index confinement, four-thread zero-jitter stream, AND beyond-word-31 reachability all hold");
    else
      $display("TB_RESULT FAIL: errors=%0d", errors);
    $finish;
  end
  initial begin #20000000; $display("TB_RESULT FAIL: timeout"); $finish; end
endmodule
