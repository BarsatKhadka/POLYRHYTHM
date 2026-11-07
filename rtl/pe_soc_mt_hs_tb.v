// pe_soc_mt_hs_tb.v -- integrated zero-jitter check on the HEAD-SORT multi-apply SoC.
// Two threads each schedule an owned-pin RISE at a common future key (20), produced early.
// With the 4-wide multi-apply, both due heads fire the SAME cycle -> uo_out[0] and uo_out[1]
// rise on the SAME clock (exact cross-thread zero jitter), with no steady-state lateness.
//   iverilog -g2012 rtl/pe_soc_mt_hs_tb.v src/pe_soc_mt_hs.v src/sequencer.v \
//            src/prog_mem_flop.v eval/headsort/pifo_headsort.v
`timescale 1ns/1ps
module mt_hs_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi;
  integer j;

  tt_um_barsat_pe_chip_mt_hs dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  reg [31:0] img [0:127];
  // SET pin p to value v after delay d (op=1)
  function [31:0] setp(input [3:0] p, input [1:0] v, input [15:0] d);
    setp = (1<<28)|(p<<24)|(v<<16)|d; endfunction

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  // record the tb at which each pin first rises; flag any steady-state (non-key-0) overdue
  integer rise0 = -1, rise1 = -1;
  reg late_steady = 0;
  always @(posedge clk) if (dut.started) begin
    if (uo_out[0] && rise0 < 0) rise0 = dut.tb;
    if (uo_out[1] && rise1 < 0) rise1 = dut.tb;
    if (dut.overdue && dut.head_key != 32'b0) late_steady <= 1'b1;
  end

  task load_and_run(input integer ncyc); begin
    rst_n = 0; ui_in = 8'b0; ui_in[2] = 1;      // cs high
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < 128; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(img[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);
    ui_in[3] = 1;                               // run
    repeat (ncyc) @(negedge clk);
  end endtask

  // Phase-2 per-thread rise recorders (distinct keys): pin0=t0, pin1=t1, pin3=t2, pin5=t3
  integer r_p0=-1, r_p1=-1, r_p3=-1, r_p5=-1;
  reg phase2=0;
  reg spill=0;   // any pin rose that NO running thread owns/scheduled (ownership leak)
  always @(posedge clk) if (dut.started && phase2) begin
    if (uo_out[0] && r_p0<0) r_p0 = dut.tb;
    if (uo_out[1] && r_p1<0) r_p1 = dut.tb;
    if (uo_out[3] && r_p3<0) r_p3 = dut.tb;
    if (uo_out[5] && r_p5<0) r_p5 = dut.tb;
    // pins 2,4,6,7 are owned but never scheduled in phase 2 -> must stay low (ownership/decode)
    if (uo_out[2] || uo_out[4] || uo_out[6] || uo_out[7]) spill <= 1'b1;
  end

  integer errors = 0;
  initial begin
    // ===================== Phase 1: equal-key zero-jitter (original) =============
    for (j = 0; j < 128; j = j + 1) img[j] = 32'h0;
    img[0]=setp(4'd0,2'd0,16'd20); img[1]=setp(4'd0,2'd1,16'd4); img[2]=32'h30000001; img[3]=(4<<28)|16'd2;
    img[32]=setp(4'd1,2'd0,16'd20); img[33]=setp(4'd1,2'd1,16'd4); img[34]=32'h30000001; img[35]=(4<<28)|16'd2;
    load_and_run(200);
    $display("P1 rise(pin0)=tb %0d  rise(pin1)=tb %0d  late_steady=%b", rise0, rise1, late_steady);
    if (rise0 < 0 || rise1 < 0) begin errors=errors+1; $display("FAIL P1: a pin never rose"); end
    else if (rise0 !== rise1) begin errors=errors+1; $display("FAIL P1: jitter %0d vs %0d", rise0, rise1); end
    if (late_steady !== 1'b0) begin errors=errors+1; $display("FAIL P1: steady lateness"); end
    ui_in[3]=0; repeat (4) @(negedge clk);

    // ===================== Phase 2: FOUR threads, DISTINCT keys, ownership =======
    // Each thread raises its OWN pin at a DISTINCT key (20/30/40/50); thread 0 carries
    // three appointments (per-thread FIFO depth 3 -> index>=2). Distinct keys exercise
    // the global-min tree / field-decode / FIFO indices; the ownership check (no
    // unscheduled owned pin, no cross-thread pin) kills the ownership/kind constants.
    for (j = 0; j < 128; j = j + 1) img[j] = 32'h0;
    // thread 0 (pin0): HIGH@20, LOW@40, HIGH@60  (depth 3)
    img[0]=setp(4'd0,2'd0,16'd20); img[1]=setp(4'd0,2'd1,16'd1);
    img[2]=setp(4'd0,2'd0,16'd19); img[3]=setp(4'd0,2'd1,16'd19);
    img[4]=32'h30000001; img[5]=(4<<28)|16'd4;
    // thread 1 (pin1): HIGH@30
    img[32]=setp(4'd1,2'd0,16'd30); img[33]=setp(4'd1,2'd1,16'd1); img[34]=32'h30000001; img[35]=(4<<28)|16'd34;
    // thread 2 (pin3): HIGH@40
    img[64]=setp(4'd3,2'd0,16'd40); img[65]=setp(4'd3,2'd1,16'd1); img[66]=32'h30000001; img[67]=(4<<28)|16'd66;
    // thread 3 (pin5): HIGH@50
    img[96]=setp(4'd5,2'd0,16'd50); img[97]=setp(4'd5,2'd1,16'd1); img[98]=32'h30000001; img[99]=(4<<28)|16'd98;
    phase2=1;
    load_and_run(260);
    $display("P2 rises p0=%0d p1=%0d p3=%0d p5=%0d spill=%b uio_oe=%02h uio_out=%02h",
             r_p0, r_p1, r_p3, r_p5, spill, uio_oe, uio_out);
    // distinct, correct keys -> min-tree / FIFO-index / field-decode coverage
    // fire lands one tb after the scheduled key (started/tb handshake); keys 20/30/40/50
    if (r_p0 !== 21) begin errors=errors+1; $display("FAIL P2: pin0 rose at %0d exp 21", r_p0); end
    if (r_p1 !== 31) begin errors=errors+1; $display("FAIL P2: pin1 rose at %0d exp 31", r_p1); end
    if (r_p3 !== 41) begin errors=errors+1; $display("FAIL P2: pin3(t2) rose at %0d exp 41", r_p3); end
    if (r_p5 !== 51) begin errors=errors+1; $display("FAIL P2: pin5(t3) rose at %0d exp 51", r_p5); end
    // ownership / decode: no unscheduled or cross-thread owned pin ever drove high
    if (spill !== 1'b0) begin errors=errors+1; $display("FAIL P2: ownership/decode leak onto an unscheduled pin"); end
    // uio path defaults observable (kills uio_oe reset + uio_out drop-assign mutants)
    if (uio_oe  !== 8'hFF) begin errors=errors+1; $display("FAIL P2: uio_oe=%02h exp FF", uio_oe); end
    if (uio_out !== 8'h00) begin errors=errors+1; $display("FAIL P2: uio_out=%02h exp 00", uio_out); end

    if (errors==0)
      $display("TB_RESULT PASS: zero-jitter (P1) + 4-thread distinct-key/ownership/uio coverage (P2)");
    else $display("TB_RESULT FAIL: %0d errors", errors);
    $finish;
  end
endmodule
