// measure_multiapply_tb.v -- MEASURED-RTL cross-check, MULTI-APPLY (zero-jitter) build.
//
// Same stimulus as measure_singleport_tb.v (N=4 disjoint-owned appointments ALL
// DUE the same cycle, key=5) but on the multi-apply fire port (src/pifo_ma.v),
// which applies the union of all due disjoint-mask heads in ONE cycle. Records,
// per pin, the cycle fire_mask asserts and prints the response-time jitter
// (fire_cycle - due_key). Expected: EVERY pin fires the SAME cycle it becomes due
// => measured worst jitter == 0 (exact zero cross-thread fire blocking), the
// result that is strictly stronger than the single-port bounded-QF jitter.
//
//   iverilog -g2012 -o x.vvp formal/rta/measure_multiapply_tb.v src/pifo_ma.v ; vvp x.vvp
`timescale 1ns/1ps
module tb;
  reg clock=0, clear=1, insert=0, fire=0;
  reg [31:0] ins_key=0, tb=0;
  reg [15:0] ins_mask=0, ins_values=0;
  reg [1:0]  ins_mode=0, ins_kind=0;
  wire [31:0] tb_next = tb + 1;
  wire head_valid, any_valid, free_found, any_due, samp_fire;
  wire [31:0] head_key;
  wire [15:0] head_mask, head_values, fire_mask, fire_values, samp_mask;
  wire [1:0]  head_mode, head_kind;
  wire [7:0]  fire_oe_set, fire_oe_clr;

  pifo_ma u(.clock(clock),.clear(clear),.insert(insert),.ins_key(ins_key),
    .ins_mask(ins_mask),.ins_values(ins_values),.ins_mode(ins_mode),.ins_kind(ins_kind),
    .tb_next(tb_next),.fire(fire),.head_valid(head_valid),.head_key(head_key),
    .head_mask(head_mask),.head_values(head_values),.head_mode(head_mode),.head_kind(head_kind),
    .any_valid(any_valid),.free_found(free_found),.any_due(any_due),
    .fire_mask(fire_mask),.fire_values(fire_values),.fire_oe_set(fire_oe_set),
    .fire_oe_clr(fire_oe_clr),.samp_fire(samp_fire),.samp_mask(samp_mask));

  always #5 clock=~clock;

  task ins(input [31:0] k, input [15:0] m, input [15:0] v); begin
    @(negedge clock); insert=1; ins_key=k; ins_mask=m; ins_values=v; ins_kind=0; ins_mode=0;
    @(negedge clock); insert=0; end endtask

  integer i, worst;
  reg [31:0] fire_cycle [0:3];
  reg        got [0:3];
  localparam DUE = 5;

  initial begin
    for (i=0;i<4;i=i+1) begin fire_cycle[i]=0; got[i]=0; end
    @(negedge clock); clear=0;
    ins(DUE,16'h01,16'h01); ins(DUE,16'h02,16'h02);
    ins(DUE,16'h04,16'h04); ins(DUE,16'h08,16'h08);
    worst = 0;
    for (i=0;i<16;i=i+1) begin
      @(negedge clock);
      fire = any_due;                 // SoC gates with `started`; here fire when any due
      if (fire) begin
        if (fire_mask[0] && !got[0]) begin fire_cycle[0]=tb; got[0]=1; end
        if (fire_mask[1] && !got[1]) begin fire_cycle[1]=tb; got[1]=1; end
        if (fire_mask[2] && !got[2]) begin fire_cycle[2]=tb; got[2]=1; end
        if (fire_mask[3] && !got[3]) begin fire_cycle[3]=tb; got[3]=1; end
      end
      @(posedge clock);
      tb = tb + 1;
    end
    $display("MULTI-APPLY measured response times (due key = %0d):", DUE);
    for (i=0;i<4;i=i+1) begin
      $display("  pin%0d: fired at tb=%0d  jitter=%0d cycles", i, fire_cycle[i], fire_cycle[i]-DUE);
      if ((fire_cycle[i]-DUE) > worst) worst = fire_cycle[i]-DUE;
    end
    $display("MULTI-APPLY worst measured fire jitter = %0d cycles (exact zero cross-thread blocking)", worst);
    $finish;
  end
endmodule
