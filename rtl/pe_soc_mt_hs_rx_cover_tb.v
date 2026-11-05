// pe_soc_mt_hs_cover_tb.v -- ADDITIVE deep coverage of the HEAD-SORT zero-jitter
// multi-thread SoC (src/pe_soc_mt_hs.v). The committed pe_soc_mt_hs_tb.v fires only TWO
// threads at a COMMON key, leaving the per-thread issue mux, ownership confinement, the
// arbiter grant/loader routing for threads 2-3, and the uio byte undifferentiated
// (E16-XL `mths` 32/58). This TB adds:
//   (1) OWNERSHIP CONFINEMENT per thread (SETM 0xFFFF + high pin index -> only own() bits).
//   (2) FOUR-thread ZERO-JITTER stream on DISTINCT pins & DISTINCT keys; EACH pin
//       (incl. t2.pin3, t3.pin5) must rise on its EXACT due tick (key+1) -- forces the
//       round-robin grant, the cur[1:0] select and the per-thread loader routing to serve
//       threads 2 and 3, and the head-sort multi-apply fire to be edge-exact.
//   (3) uio byte + output-enable checked exactly (reset + drive paths).
//   iverilog -g2012 rtl/pe_soc_mt_hs_cover_tb.v src/pe_soc_mt_hs.v src/sequencer.v \
//            src/prog_mem_flop.v src/pifo_headsort.v
`timescale 1ns/1ps
module mt_hs_rx_cover_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, j, errors = 0;

  tt_um_barsat_pe_chip_mt_hs_rx dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  reg [31:0] img [0:127];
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
    for (wi = 0; wi < 128; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(img[wi][bi]);
    // run with cs LOW (loader gated by ~run): makes `run` distinguishable from host_cs.
    ui_in[2] = 0; repeat (4) @(negedge clk);
    ui_in[3] = 1; repeat (ncyc) @(negedge clk);
  end endtask
  task clr_img; begin for (j=0;j<128;j=j+1) img[j]=32'h0; end endtask
  task spin_at(input integer base, input integer idx); begin
    img[base+idx]   = 32'h30000001;
    img[base+idx+1] = (4<<28) | idx[15:0];
  end endtask

  // (0) reset state + cold-start lateness flag
  reg late_ever = 0;
  always @(posedge clk) if (dut.late) late_ever = 1;
  task test_reset; begin
    rst_n = 0; ui_in = 8'b0; ui_in[2] = 1;
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    @(negedge clk);
    if (dut.started !== 1'b0) begin errors=errors+1;
      $display("  RESET FAIL dut.started=%b after rst_n (exp 0 -- time base must not run before an appointment)", dut.started); end
    if (dut.uio_oe !== 8'hFF) begin errors=errors+1;
      $display("  RESET FAIL dut.uio_oe=%02h after rst_n (exp FF)", dut.uio_oe); end
  end endtask

  // (1) ownership confinement, one thread at a time
  integer g;
  task test_own; begin
    for (g = 0; g < 4; g = g + 1) begin
      clr_img;
      img[32*g+0] = loadw(16'hFFFF);
      img[32*g+1] = setm(16'hFFFF, 2'b00);
      spin_at(32*g, 2);
      load_and_run(200);
      if (uo_out !== ownlow(g)) begin errors=errors+1;
        $display("  OWN FAIL t%0d uo_out=%02h exp %02h", g, uo_out, ownlow(g)); end
      if (uio_out !== 8'h00) begin errors=errors+1;
        $display("  OWN FAIL t%0d uio_out=%02h exp 00", g, uio_out); end
      if (uio_oe !== 8'hFF) begin errors=errors+1;
        $display("  OWN FAIL t%0d uio_oe=%02h exp FF", g, uio_oe); end
    end
  end endtask

  // (1b) high pin index confinement
  task test_highidx; begin
    clr_img;
    img[0]  = setp(4'd8,  2'd1, 16'd0); spin_at(0, 1);
    img[32] = setp(4'd9,  2'd1, 16'd0); spin_at(32, 1);
    img[64] = setp(4'd11, 2'd1, 16'd0); spin_at(64, 1);
    img[96] = setp(4'd13, 2'd1, 16'd0); spin_at(96, 1);
    load_and_run(200);
    if (uo_out !== 8'h00) begin errors=errors+1;
      $display("  HIGHIDX FAIL uo_out=%02h exp 00", uo_out); end
    if (uio_out !== 8'h00) begin errors=errors+1;
      $display("  HIGHIDX FAIL uio_out=%02h exp 00", uio_out); end
  end endtask

  // (2) four-thread zero-jitter exact-tick stream on distinct pins/keys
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
    img[0]  = setp(4'd0,2'd0,16'd50); img[1]  = setp(4'd0,2'd1,16'd4); spin_at(0,2);
    img[32] = setp(4'd1,2'd0,16'd60); img[33] = setp(4'd1,2'd1,16'd4); spin_at(32,2);
    img[64] = setp(4'd3,2'd0,16'd70); img[65] = setp(4'd3,2'd1,16'd4); spin_at(64,2);
    img[96] = setp(4'd5,2'd0,16'd80); img[97] = setp(4'd5,2'd1,16'd4); spin_at(96,2);
    rise0=-1; rise1=-1; rise3=-1; rise5=-1; late_steady=0;
    load_and_run(300);
    if (rise0 !== 51) begin errors=errors+1; $display("  STREAM FAIL pin0 rose @%0d exp 51 (t0)", rise0); end
    if (rise1 !== 61) begin errors=errors+1; $display("  STREAM FAIL pin1 rose @%0d exp 61 (t1)", rise1); end
    if (rise3 !== 71) begin errors=errors+1; $display("  STREAM FAIL pin3 rose @%0d exp 71 (t2 -- grant/loader for thread 2)", rise3); end
    if (rise5 !== 81) begin errors=errors+1; $display("  STREAM FAIL pin5 rose @%0d exp 81 (t3 -- grant/loader for thread 3)", rise5); end
    if (late_steady) begin errors=errors+1; $display("  STREAM FAIL steady-state overdue"); end
    if (uio_oe !== 8'hFF) begin errors=errors+1; $display("  STREAM FAIL uio_oe=%02h exp FF", uio_oe); end
    if (uio_out !== 8'h00) begin errors=errors+1; $display("  STREAM FAIL uio_out=%02h exp 00", uio_out); end
  end endtask

  initial begin
    test_reset;
    test_own;
    test_highidx;
    test_stream;
    // the head-sort cold start (first key-0 appointments overdue by the issue latency)
    // must latch `late` -- pins down the overdue->late assignment.
    if (!late_ever) begin errors=errors+1;
      $display("  LATE FAIL dut.late never latched across cold starts (overdue->late path dead)"); end
    if (errors == 0)
      $display("TB_RESULT PASS: mt_hs deep coverage -- ownership confinement per-thread (SETM 0xFFFF + high-index confined to own()), four-thread zero-jitter stream on distinct pins/keys (each incl t2.pin3 & t3.pin5 rises at key+1, no steady overdue), uio byte+oe exact");
    else
      $display("TB_RESULT FAIL: errors=%0d", errors);
    $finish;
  end
endmodule
