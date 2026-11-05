// pe_soc_mt_hs_rx_telemetry_tb.v -- ADDITIVE coverage of the PIFO global-min TELEMETRY
// (src/pifo_headsort_rx.v): head_key (min-key compare tree) and head_tid (lowest-index
// thread holding the global-min key). The committed basket never observes these signals,
// so the min2key tie-break / input-select and the head_tid priority mux survive mutation.
// Both are real combinational outputs of the scheduling fabric (SoC wires dut.head_key /
// dut.head_tid); we OBSERVE them hierarchically with scenarios of DISTINCT per-thread keys
// (and ties) so the global-min index + key are known and checkable.
//
//   iverilog -g2012 -o X rtl/pe_soc_mt_hs_rx_telemetry_tb.v src/pe_soc_mt_hs_rx.v \
//            src/sequencer.v src/prog_mem_flop.v src/pifo_headsort_rx.v ; vvp X
`timescale 1ns/1ps
module mt_hs_rx_telemetry_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, j, errors = 0;
  reg running = 0;

  tt_um_barsat_pe_chip_mt_hs_rx dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  reg [31:0] img [0:127];
  task clr_img; begin for (j=0;j<128;j=j+1) img[j]=32'h0; end endtask
  function [31:0] loadw(input [15:0] v); loadw = v; endfunction                 // op0 LOAD imm
  function [31:0] sample(input [15:0] mask); sample = 32'h70100000 | mask; endfunction // op7 kind01

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask
  task load128; begin
    running = 0;
    rst_n = 0; ui_in = 8'b0; ui_in[2] = 1;
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < 128; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(img[wi][bi]);
    ui_in = 8'b0; ui_in[3] = 1'b1;   // keep run asserted after load
    repeat (4) @(negedge clk);
    running = 1;
  end endtask

  // owned sample-pin MASK per thread
  function [15:0] omask(input integer t);
    case (t) 0:omask=16'h0001; 1:omask=16'h0002; 2:omask=16'h0008; default:omask=16'h0020; endcase
  endfunction

  // one pending SAMPLE appointment per thread at key ~ delta (LOAD delta; SAMPLE pin; spin).
  // delta==0 => thread just spins (no head, hv=0).
  task build(input [15:0] d0, input [15:0] d1, input [15:0] d2, input [15:0] d3); begin
    clr_img;
    if (d0!=0) begin img[0]=loadw(d0);  img[1]=sample(omask(0)); img[2]=32'h30000001; img[3]=32'h40000002; end
    else       begin img[0]=32'h30000001; img[1]=32'h40000000; end
    if (d1!=0) begin img[32]=loadw(d1); img[33]=sample(omask(1));img[34]=32'h30000001; img[35]=32'h40000002; end
    else       begin img[32]=32'h30000001; img[33]=32'h40000000; end
    if (d2!=0) begin img[64]=loadw(d2); img[65]=sample(omask(2));img[66]=32'h30000001; img[67]=32'h40000002; end
    else       begin img[64]=32'h30000001; img[65]=32'h40000000; end
    if (d3!=0) begin img[96]=loadw(d3); img[97]=sample(omask(3));img[98]=32'h30000001; img[99]=32'h40000002; end
    else       begin img[96]=32'h30000001; img[97]=32'h40000000; end
  end endtask

  reg [1:0] obs_tid; reg [31:0] obs_key;
  // sample head_tid/head_key at a tb safely before the earliest key fires
  task run_at(input [15:0] d0, input [15:0] d1, input [15:0] d2, input [15:0] d3,
              input [15:0] sample_tb); begin
    build(d0,d1,d2,d3);
    load128;
    // wait until started and tb reaches the sample point
    while (!(dut.started && dut.tb >= sample_tb)) @(negedge clk);
    obs_tid = dut.head_tid; obs_key = dut.head_key;
    running = 0;
    repeat (4) @(negedge clk);
  end endtask

  task chk_tel(input [1:0] exp_tid, input [31:0] key_lo, input [31:0] key_hi,
              input [8*20:1] name); begin
    $display("  [%0s] head_tid=%0d (exp %0d)  head_key=%0d (exp %0d..%0d)",
             name, obs_tid, exp_tid, obs_key, key_lo, key_hi);
    if (obs_tid !== exp_tid) begin errors=errors+1;
      $display("    FAIL head_tid=%0d exp %0d", obs_tid, exp_tid); end
    if (obs_key < key_lo || obs_key > key_hi) begin errors=errors+1;
      $display("    FAIL head_key=%0d out of [%0d,%0d]", obs_key, key_lo, key_hi); end
  end endtask

  initial begin
    // Each thread's SETP schedules key ~ delta (rises at delta+1). Keys spaced by 100 so a
    // few ticks of per-thread issue jitter cannot reorder the ranking. Sample at tb=40,
    // well before the smallest key (>=100) fires.
    // sole-min on each thread (also exercises the lowest-index priority mux positions):
    run_at(16'd100,16'd200,16'd300,16'd400, 16'd40); chk_tel(2'd0, 90,120, "t0 min");
    run_at(16'd200,16'd100,16'd300,16'd400, 16'd40); chk_tel(2'd1, 90,120, "t1 min");
    run_at(16'd300,16'd200,16'd100,16'd400, 16'd40); chk_tel(2'd2, 90,120, "t2 min");
    run_at(16'd400,16'd300,16'd200,16'd100, 16'd40); chk_tel(2'd3, 90,120, "t3 min");
    // thread pending-but-not-min: thread0 has a (large-key) head but is NOT min -> must not
    // be reported; min is t2.  (kills '&'->'|' on the thread0 branch.)
    run_at(16'd400,16'd0, 16'd100,16'd0,  16'd40); chk_tel(2'd2, 90,120, "t0 hv not min");
    // thread1 pending but not min (t0 absent), min t3 -> kills '&'->'|' on thread1 branch.
    run_at(16'd0,  16'd400,16'd0, 16'd100,16'd40); chk_tel(2'd3, 90,120, "t1 hv not min");
    // thread2 pending but not min (t0,t1 absent), min t3 -> kills '&'->'|' on thread2 branch.
    run_at(16'd0,  16'd0, 16'd400,16'd100,16'd40); chk_tel(2'd3, 90,120, "t2 hv not min");
    // thread0 ABSENT, thread1 sole min -> head_tid must be 1 (kills hv[1]->hv[0] on t1 branch)
    run_at(16'd0,  16'd100,16'd300,16'd400,16'd40); chk_tel(2'd1, 90,120, "t0 absent t1 min");
    // thread0,1 ABSENT, thread2 sole min -> head_tid must be 2 (kills hv[2]->hv[1] on t2 branch)
    run_at(16'd0,  16'd0, 16'd100,16'd400,16'd40); chk_tel(2'd2, 90,120, "t01 absent t2 min");
    // ties: lowest index must win
    run_at(16'd100,16'd100,16'd300,16'd400,16'd40); chk_tel(2'd0, 90,120, "tie t0<t1");
    run_at(16'd0,  16'd0, 16'd100,16'd100,16'd40); chk_tel(2'd2, 90,120, "tie t2<t3");

    if (errors==0)
      $display("TB_RESULT PASS: PIFO global-min telemetry correct -- head_tid is the lowest-index thread holding the min key and head_key is that min key, across sole-min on each thread, pending-but-not-min, and tie cases");
    else
      $display("TB_RESULT FAIL: errors=%0d", errors);
    $finish;
  end
endmodule
