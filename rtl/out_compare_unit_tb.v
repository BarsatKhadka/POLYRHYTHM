// out_compare_unit_tb.v -- proves the per-pin output-compare unit fires EDGE-EXACTLY,
// matching the central design's semantics (fire on tb>=ft; value applied on that posedge,
// i.e. pin visible at ft+1), handles overdue (late), and re-arms for a following edge.
//   iverilog -g2012 -o /tmp/ocu.vvp rtl/out_compare_unit_tb.v rtl/out_compare_unit.v && vvp /tmp/ocu.vvp
`timescale 1ns/1ps
`default_nettype none
module out_compare_unit_tb;
  reg clk=0, rst=1, load=0, load_val=0, load_drive=1;
  reg [31:0] tb=0, load_ft=0;
  wire pin_q, oe_q, fired, late;
  integer errors=0;

  out_compare_unit dut(.clk(clk), .rst(rst), .tb(tb),
    .load(load), .load_ft(load_ft), .load_val(load_val), .load_drive(load_drive),
    .pin_q(pin_q), .oe_q(oe_q), .fired(fired), .late(late));

  always #5 clk = ~clk;
  // free-running time base, started after reset
  always @(posedge clk) if (!rst) tb <= tb + 32'd1;

  task do_load(input [31:0] ft, input v, input d);
    begin @(negedge clk); load<=1; load_ft<=ft; load_val<=v; load_drive<=d;
          @(negedge clk); load<=0; end
  endtask

  initial begin
    @(negedge clk); rst<=0; @(negedge clk);   // tb starts counting (tb=0,1,2,...)

    // ---- Test 1: edge-exact fire. Load (ft=20, val=1) well ahead; expect pin_q=1 at tb=21
    //      (fire on tb>=20 -> value applied that posedge -> visible at 21), not before.
    do_load(32'd20, 1'b1, 1'b1);
    @(posedge clk); while (tb < 32'd19) @(posedge clk);
    #1; if (pin_q !== 1'b0) begin errors=errors+1; $display("T1 FAIL: pin_q high early at tb=%0d", tb); end
    @(posedge clk);  // now tb advanced to 20; the fire posedge (tb was 20>=20) applies value
    @(posedge clk); #1;   // settle: pin_q should be 1 by the time tb==21
    if (pin_q !== 1'b1) begin errors=errors+1; $display("T1 FAIL: pin_q not set, tb=%0d pin=%b", tb, pin_q); end
    else $display("T1 PASS: edge-exact fire at ft=20 (pin_q=1 by tb=%0d), no early edge", tb);
    if (late !== 1'b0) begin errors=errors+1; $display("T1 FAIL: late set on on-time fire"); end

    // ---- Test 2: overdue load (ft already in the past) -> fires immediately + late.
    do_load(tb - 32'd3, 1'b0, 1'b1);  // ft 3 ticks ago
    @(posedge clk); #1;
    if (pin_q !== 1'b0) begin errors=errors+1; $display("T2 FAIL: overdue value not applied"); end
    if (late !== 1'b1) begin errors=errors+1; $display("T2 FAIL: late not set on overdue"); end
    if (errors==0 || late===1'b1) $display("T2 PASS: overdue fires immediately, late=%b", late);

    // ---- Test 3: re-arm for a following edge (HIZ release at a future tick).
    do_load(tb + 32'd8, 1'b1, 1'b0);  // drive=0 -> release (oe low) at ft
    repeat (12) @(posedge clk); #1;
    if (oe_q !== 1'b0) begin errors=errors+1; $display("T3 FAIL: oe not released, oe=%b", oe_q); end
    else $display("T3 PASS: re-armed + applied HIZ release (oe_q=0)");

    if (errors==0) $display("OUT-COMPARE-UNIT PASS: local fire is edge-exact (tb>=ft, value@ft+1), overdue->late, re-arms.");
    else           $display("OUT-COMPARE-UNIT FAIL: %0d errors", errors);
    $finish;
  end
endmodule
`default_nettype wire
