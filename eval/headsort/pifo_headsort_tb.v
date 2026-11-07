// Zero-jitter functional check: 4 appointments (one per thread, disjoint pins) all due the
// SAME tick must ALL fire that cycle -- no serialization, no jitter.
`timescale 1ns/1ps
`default_nettype none
module pifo_headsort_tb;
  reg clock=0, clear=1, insert=0;
  reg [1:0] ins_tid=0;
  reg [31:0] tb=0, ins_key=0;
  reg [15:0] ins_mask=0, ins_values=0;
  reg [1:0] ins_mode=0, ins_kind=0;
  wire any_due; wire [3:0] fire_mask_t; wire [15:0] fire_mask, fire_values;
  wire head_valid; wire [31:0] head_key; wire [1:0] head_tid; wire [3:0] admit_full;

  pifo_headsort dut(.clock(clock),.clear(clear),.run_en(1'b1),.tb(tb),.insert(insert),.ins_tid(ins_tid),
    .ins_key(ins_key),.ins_mask(ins_mask),.ins_values(ins_values),.ins_mode(ins_mode),
    .ins_kind(ins_kind),.any_due(any_due),.fire_mask_t(fire_mask_t),.fire_mask(fire_mask),
    .fire_values(fire_values),.head_valid(head_valid),.head_key(head_key),.head_tid(head_tid),
    .admit_full(admit_full));

  always #5 clock = ~clock;
  task ins(input [1:0] tid, input [31:0] k, input [15:0] m, input [15:0] v);
    begin @(negedge clock); insert=1; ins_tid=tid; ins_key=k; ins_mask=m; ins_values=v; ins_mode=0; ins_kind=0;
      @(negedge clock); insert=0; end
  endtask

  integer errors=0;
  initial begin
    @(negedge clock); clear=0;
    // 4 appointments, one per thread, all key=5, DISJOINT single-pin masks
    ins(0, 32'd5, 16'h0001, 16'h0001);
    ins(1, 32'd5, 16'h0002, 16'h0002);
    ins(2, 32'd5, 16'h0004, 16'h0004);
    ins(3, 32'd5, 16'h0008, 16'h0008);
    // advance time base to the due instant
    @(negedge clock); tb = 32'd5;
    #1;
    $display("tb=%0d any_due=%b fire_mask_t=%b fire_mask=%04h fire_values=%04h", tb, any_due, fire_mask_t, fire_mask, fire_values);
    if (any_due !== 1'b1) begin errors=errors+1; $display("FAIL: nothing due"); end
    if (fire_mask_t !== 4'b1111) begin errors=errors+1; $display("FAIL: not all 4 threads fire same cycle (jitter!) fire_mask_t=%b", fire_mask_t); end
    if (fire_mask !== 16'h000F) begin errors=errors+1; $display("FAIL: union mask wrong %04h", fire_mask); end
    if (fire_values !== 16'h000F) begin errors=errors+1; $display("FAIL: union values wrong %04h", fire_values); end
    // after one cycle all four should be popped -> queue empty
    @(negedge clock); #1;
    if (any_due !== 1'b0 || head_valid !== 1'b0) begin errors=errors+1; $display("FAIL: not all popped after one fire cycle (head_valid=%b)", head_valid); end
    else $display("all four popped in one cycle -> empty");

    // ===================== Phase 2: DISTINCT keys + global-min telemetry ==========
    // The Phase-1 all-equal-key stimulus leaves the global-min tree, the per-thread
    // FIFO indices (depth>=2), and the head_key/head_tid telemetry undifferentiated.
    // Phase 2 uses DISTINCT, per-thread-monotone keys and checks head_key/head_tid is
    // the exact global minimum as heads pop in key order -- exercising the min-tree
    // compare/tie-break arms and per-thread FIFO depth>=2.
    clear=1; @(negedge clock); @(negedge clock); clear=0; tb=0;
    ins(0, 32'd10, 16'h0001, 16'h0001);   // thread 0 FIFO: 10,20,30 (monotone, depth 3 -> index>=2)
    ins(0, 32'd20, 16'h0001, 16'h0001);
    ins(0, 32'd30, 16'h0001, 16'h0001);
    ins(1, 32'd15, 16'h0002, 16'h0002);   // thread 1: 15
    ins(2, 32'd25, 16'h0004, 16'h0004);   // thread 2: 25
    @(negedge clock); #1;
    // global minimum across thread heads {10,15,25} is key=10 on thread 0
    if (head_valid !== 1'b1) begin errors=errors+1; $display("FAIL P2: no head"); end
    if (head_key  !== 32'd10) begin errors=errors+1; $display("FAIL P2: head_key=%0d exp 10 (global-min telemetry)", head_key); end
    if (head_tid  !== 2'd0)   begin errors=errors+1; $display("FAIL P2: head_tid=%0d exp 0", head_tid); end
    // fire at t=10: only thread 0's head is due
    @(negedge clock); tb=32'd10; #1;
    if (fire_mask_t !== 4'b0001) begin errors=errors+1; $display("FAIL P2: t=10 fire_mask_t=%b exp 0001", fire_mask_t); end
    @(negedge clock); #1;
    // thread 0 head advances to 20; new global min across {20,15,25} is key=15 on thread 1
    if (head_key !== 32'd15 || head_tid !== 2'd1) begin errors=errors+1; $display("FAIL P2: after pop head=%0d/tid%0d exp 15/1", head_key, head_tid); end
    // fire at t=20: thread 1 (15) and thread 0 (20) both now <= tb -> both due, distinct threads
    @(negedge clock); tb=32'd20; #1;
    if (fire_mask_t !== 4'b0011) begin errors=errors+1; $display("FAIL P2: t=20 fire_mask_t=%b exp 0011", fire_mask_t); end
    @(negedge clock); #1;
    // remaining: thread 0 head=30, thread 2 head=25 -> global min 25 on thread 2
    if (head_key !== 32'd25 || head_tid !== 2'd2) begin errors=errors+1; $display("FAIL P2: tail head=%0d/tid%0d exp 25/2", head_key, head_tid); end

    // ===================== Phase 3: unique-min with empty pair-partner ============
    // Exercises the head-valid reduction arms of the min tree (v01=hv[0]|hv[1],
    // v23=hv[2]|hv[3]): with thread 0 the unique minimum and thread 1 EMPTY, the min
    // must still select thread 0 -- an OR->AND mutation of v01 would drop thread 0 and
    // mis-report the head. Symmetrically for v23 with thread 2 min and thread 3 empty.
    clear=1; @(negedge clock); @(negedge clock); clear=0; tb=0;
    ins(0, 32'd5,  16'h0001, 16'h0001);   // thread 0 unique min; thread 1 EMPTY
    ins(2, 32'd40, 16'h0004, 16'h0004);   // thread 2 present, larger
    @(negedge clock); #1;
    if (head_key !== 32'd5 || head_tid !== 2'd0) begin errors=errors+1; $display("FAIL P3a: head=%0d/tid%0d exp 5/0 (v01 reduction)", head_key, head_tid); end
    clear=1; @(negedge clock); @(negedge clock); clear=0; tb=0;
    ins(2, 32'd7,  16'h0004, 16'h0004);   // thread 2 unique min; thread 3 EMPTY
    ins(0, 32'd40, 16'h0001, 16'h0001);   // thread 0 present, larger
    @(negedge clock); #1;
    if (head_key !== 32'd7 || head_tid !== 2'd2) begin errors=errors+1; $display("FAIL P3b: head=%0d/tid%0d exp 7/2 (v23 reduction)", head_key, head_tid); end

    if (errors==0) $display("TB_RESULT PASS: zero-jitter equal-key fire + distinct-key global-min telemetry and per-thread FIFO depth>=2");
    else $display("TB_RESULT FAIL: %0d errors", errors);
    $finish;
  end
endmodule
`default_nettype wire
