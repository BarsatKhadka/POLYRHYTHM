// pifo_headsort_distinct_tb.v -- DISTINCT-KEY coverage of the head-sort PIFO global-min
// telemetry (head_key / head_valid / head_tid), the exact path the existing
// pifo_headsort_tb.v leaves undifferentiated because it only ever fires 4 EQUAL-key heads.
//
// This additive unit TB drives the per-thread FIFOs with DISTINCT keys and with
// single-thread / partial populations, then checks the global-min compare tree
// (min2key, v01/v23 validity-OR, k01/k23 reduction, head_tid lowest-index select)
// cell by cell. Closes the E16-XL `hs` coverage-gap survivors in L113-L129.
//   iverilog -g2012 eval/headsort/pifo_headsort_distinct_tb.v src/pifo_headsort.v
`timescale 1ns/1ps
`default_nettype none
module pifo_headsort_distinct_tb;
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

  integer errors=0;

  // insert one appointment into thread tid's FIFO (pin mask irrelevant to the min-tree)
  task ins(input [1:0] tid, input [31:0] k);
    begin @(negedge clock); insert=1; ins_tid=tid; ins_key=k;
      ins_mask=(16'b1<<tid); ins_values=(16'b1<<tid); ins_mode=0; ins_kind=0;
      @(negedge clock); insert=0; end
  endtask
  task do_clear; begin @(negedge clock); clear=1; @(negedge clock); clear=0; end endtask

  task chk(input [8*24-1:0] tag, input ev, input [31:0] ek, input [1:0] etid);
    begin
      #1;
      if (head_valid !== ev) begin errors=errors+1;
        $display("FAIL[%0s]: head_valid=%b exp %b", tag, head_valid, ev); end
      if (ev) begin
        if (head_key !== ek) begin errors=errors+1;
          $display("FAIL[%0s]: head_key=%0d exp %0d", tag, head_key, ek); end
        if (head_tid !== etid) begin errors=errors+1;
          $display("FAIL[%0s]: head_tid=%0d exp %0d", tag, head_tid, etid); end
      end
    end
  endtask

  initial begin
    @(negedge clock); clear=0;

    // -- Phase A: SINGLE-thread populations -> each validity-OR arm (v01=hv0|hv1,
    //    v23=hv2|hv3) and each head_tid arm must fire on its own. Catches the OR->AND
    //    flips and the hv[]/hkey[] index-offby1 drops on v23/k23.
    do_clear; ins(2'd0, 32'd111); chk("A-t0only", 1'b1, 32'd111, 2'd0);
    do_clear; ins(2'd1, 32'd122); chk("A-t1only", 1'b1, 32'd122, 2'd1);
    do_clear; ins(2'd2, 32'd133); chk("A-t2only", 1'b1, 32'd133, 2'd2);
    do_clear; ins(2'd3, 32'd144); chk("A-t3only", 1'b1, 32'd144, 2'd3);
    do_clear; chk("A-empty", 1'b0, 32'd0, 2'd0);

    // -- Phase B: all four DISTINCT keys, global min rotates over all four tids so every
    //    head_tid branch + both k01/k23 compare arms are exercised with a<b (catches the
    //    min2key arm-swap and the k01/k23 index drops).
    do_clear; ins(2'd0,32'd100); ins(2'd1,32'd200); ins(2'd2,32'd300); ins(2'd3,32'd400);
    chk("B-min-t0", 1'b1, 32'd100, 2'd0);
    do_clear; ins(2'd0,32'd400); ins(2'd1,32'd100); ins(2'd2,32'd300); ins(2'd3,32'd200);
    chk("B-min-t1", 1'b1, 32'd100, 2'd1);
    do_clear; ins(2'd0,32'd400); ins(2'd1,32'd300); ins(2'd2,32'd100); ins(2'd3,32'd200);
    chk("B-min-t2", 1'b1, 32'd100, 2'd2);
    do_clear; ins(2'd0,32'd400); ins(2'd1,32'd300); ins(2'd2,32'd200); ins(2'd3,32'd100);
    chk("B-min-t3", 1'b1, 32'd100, 2'd3);

    // -- Phase C: partial pairs so k01/k23 see one invalid operand (min2key !va / !vb
    //    arms) AND the cross-pair min picks the right half.
    do_clear; ins(2'd1,32'd50); ins(2'd2,32'd60); ins(2'd3,32'd70);     // t0 empty
    chk("C-t0empty", 1'b1, 32'd50, 2'd1);
    do_clear; ins(2'd0,32'd70); ins(2'd3,32'd50);                       // only 0 and 3
    chk("C-0and3", 1'b1, 32'd50, 2'd3);
    do_clear; ins(2'd0,32'd40); ins(2'd1,32'd60);                       // k01 a<b strict
    chk("C-01-min", 1'b1, 32'd40, 2'd0);
    do_clear; ins(2'd2,32'd60); ins(2'd3,32'd40);                       // k23 b<a
    chk("C-23-min", 1'b1, 32'd40, 2'd3);

    // -- Phase D: EQUAL keys across pairs -> lowest-index tie-break (head_tid ordering).
    do_clear; ins(2'd0,32'd77); ins(2'd2,32'd77);
    chk("D-tie-0lt2", 1'b1, 32'd77, 2'd0);
    do_clear; ins(2'd1,32'd77); ins(2'd3,32'd77);
    chk("D-tie-1lt3", 1'b1, 32'd77, 2'd1);

    if (errors==0)
      $display("TB_RESULT PASS: head-sort global-min telemetry exact under distinct keys, single/partial populations and ties (head_key + head_tid + validity-OR all differentiated)");
    else
      $display("TB_RESULT FAIL: %0d errors", errors);
    $finish;
  end
endmodule
`default_nettype wire
