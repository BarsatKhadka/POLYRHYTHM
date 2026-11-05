// pe_soc_mt_hs_rx_arb2_tb.v -- ADDITIVE deep coverage of the WAITPIN-SKIP ARBITER on the
// real RTL (src/pe_soc_mt_hs_rx.v). The committed 5-TB basket only ever parks ONE thread
// on WAITPIN, so the next-candidate skip pointers (cur0+1/+2/+3), the all-parked idle
// (grant_ok=0), and the round-robin pointer DIRECTION are left under-exercised.
//
// METHOD: all four threads loop-park on a WAITPIN of their OWN owned input pin; we release
// them in a STAIRCASE (all4 -> {0,1,2} -> {1,2} -> {2} -> none) so the parked-set takes
// several distinct multi-bit patterns while cur0 sweeps 0..3 every 8 cycles. Each cycle we
//   (1) recompute the CORRECT granted thread + grant_ok from dut.cur0 and dut.is_waitpin
//       (the arbiter's own inputs) with the reference priority chain, and compare to the
//       DUT's dut.cur / dut.grant_ok  -- pins down cur0+1/+2/+3 and the all-parked idle;
//   (2) assert the round-robin pointer dut.cur0 only ever steps by 0 or +1 (mod 4) -- pins
//       down the sched increment direction.
// No thread emits, so this is a pure control-plane oracle (dut.started stays 0 under the
// all-parked phase, which is exactly the point).
//
//   iverilog -g2012 -o X rtl/pe_soc_mt_hs_rx_arb2_tb.v src/pe_soc_mt_hs_rx.v \
//            src/sequencer.v src/prog_mem_flop.v src/pifo_headsort_rx.v ; vvp X
`timescale 1ns/1ps
module mt_hs_rx_arb2_tb;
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

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  // Load 128 words; leave running=0, caller takes over ui_in.
  task load128; begin
    running = 0;
    rst_n = 0; ui_in = 8'b0; ui_in[2] = 1;
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < 128; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(img[wi][bi]);
    ui_in = 8'b0;
    repeat (4) @(negedge clk);
    running = 1;
  end endtask

  // ---- reference-model arbiter oracle + round-robin direction check ----
  reg        chk_en = 0;
  reg [1:0]  exp_cur, c0r, c1r, c2r, c3r;
  reg        exp_grant;
  reg [1:0]  prev_cur0;
  reg        seen_prev = 0;
  reg [1:0]  ddir;
  reg        arb_cur_fail = 0, arb_grant_fail = 0, dir_fail = 0;
  // sample on negedge: all combinational settled from the posedge update
  always @(negedge clk) if (running && chk_en) begin
    if (^dut.is_waitpin !== 1'bx && dut.cur0 !== 2'bxx) begin
      // (1) reference priority chain (must match RTL lines 136-142 exactly)
      c0r = dut.cur0; c1r = dut.cur0 + 2'd1; c2r = dut.cur0 + 2'd2; c3r = dut.cur0 + 2'd3;
      exp_grant = 1'b1;
      if      (!dut.is_waitpin[c0r]) exp_cur = c0r;
      else if (!dut.is_waitpin[c1r]) exp_cur = c1r;
      else if (!dut.is_waitpin[c2r]) exp_cur = c2r;
      else if (!dut.is_waitpin[c3r]) exp_cur = c3r;
      else begin exp_cur = c0r; exp_grant = 1'b0; end
      if (dut.cur      !== exp_cur)   arb_cur_fail   <= 1'b1;
      if (dut.grant_ok !== exp_grant) arb_grant_fail <= 1'b1;
      // (2) round-robin pointer may only step by 0 or +1 (mod 4)
      if (seen_prev) begin
        ddir = (dut.cur0 - prev_cur0) & 2'd3;
        if (ddir != 2'd0 && ddir != 2'd1) dir_fail <= 1'b1;
      end
      prev_cur0 <= dut.cur0; seen_prev <= 1'b1;
    end
  end

  // park-pattern coverage witnesses (so we KNOW the decisive patterns actually occurred)
  reg saw_all4 = 0, saw_012 = 0, saw_12 = 0, saw_2 = 0;
  always @(negedge clk) if (running && chk_en && (^dut.is_waitpin !== 1'bx)) begin
    case (dut.is_waitpin)
      4'b1111: saw_all4 <= 1'b1;   // all parked
      4'b0111: saw_012  <= 1'b1;   // threads 0,1,2 parked (bit3=thread3 free)
      4'b0110: saw_12   <= 1'b1;   // threads 1,2 parked
      4'b0100: saw_2    <= 1'b1;   // thread2 parked
      default: ;
    endcase
  end

  // each thread loop-parks on WAITPIN of an OWNED pin, then spins once released
  //   t0 pin0, t1 pin1, t2 pin4, t3 pin5  (all controllable, none == run/cs)
  task build_pages; begin
    clr_img;
    img[0]  = 32'h60010000; img[1]  = 32'h30000001; img[2]  = 32'h40000001; // t0 WAITPIN pin0==1
    img[32] = 32'h61010000; img[33] = 32'h30000001; img[34] = 32'h40000001; // t1 WAITPIN pin1==1
    img[64] = 32'h64010000; img[65] = 32'h30000001; img[66] = 32'h40000001; // t2 WAITPIN pin4==1
    img[96] = 32'h65010000; img[97] = 32'h30000001; img[98] = 32'h40000001; // t3 WAITPIN pin5==1
  end endtask

  // hold run asserted; set the four release lines (1=release that thread)
  task drive(input r0, input r1, input r2, input r3); begin
    ui_in[3] = 1'b1;  // run
    ui_in[2] = 1'b0;  // host_cs idle
    ui_in[0] = r0;    // t0 wait line (pin0)
    ui_in[1] = r1;    // t1 wait line (pin1)
    ui_in[4] = r2;    // t2 wait line (pin4)
    ui_in[5] = r3;    // t3 wait line (pin5)
  end endtask

  initial begin
    build_pages;
    load128;
    // window A: all four parked
    drive(0,0,0,0); repeat (6) @(negedge clk); chk_en = 1; repeat (90) @(negedge clk);
    // window B: release t3 -> {0,1,2} parked
    drive(0,0,0,1); repeat (90) @(negedge clk);
    // window C: release t0 -> {1,2} parked
    drive(1,0,0,1); repeat (90) @(negedge clk);
    // window D: release t1 -> {2} parked
    drive(1,1,0,1); repeat (90) @(negedge clk);
    // window E: release t2 -> none parked
    drive(1,1,1,1); repeat (60) @(negedge clk);
    running = 0;

    if (arb_cur_fail)   begin errors=errors+1; $display("  ARB FAIL: dut.cur != reference grant (skip pointer cur0+1/+2/+3 wrong)"); end
    if (arb_grant_fail) begin errors=errors+1; $display("  ARB FAIL: dut.grant_ok != reference (all-parked idle wrong)"); end
    if (dir_fail)       begin errors=errors+1; $display("  ARB FAIL: round-robin pointer cur0 stepped by !=+1 (sched direction wrong)"); end
    // require the decisive park patterns to have actually been observed
    if (!saw_all4) begin errors=errors+1; $display("  COVERAGE FAIL: never observed all-four-parked (grant_ok idle untested)"); end
    if (!saw_012)  begin errors=errors+1; $display("  COVERAGE FAIL: never observed {0,1,2} parked (c3/c2/c1 skip untested)"); end
    if (!saw_12)   begin errors=errors+1; $display("  COVERAGE FAIL: never observed {1,2} parked"); end
    if (!saw_2)    begin errors=errors+1; $display("  COVERAGE FAIL: never observed {2} parked"); end

    if (errors==0)
      $display("TB_RESULT PASS: WAITPIN-skip arbiter matches the reference priority chain (cur0+1/+2/+3) across all multi-park patterns incl all-four-parked idle (grant_ok=0), and the round-robin pointer advances +1 -- deep arbiter coverage");
    else
      $display("TB_RESULT FAIL: errors=%0d", errors);
    $finish;
  end
endmodule
