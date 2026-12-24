// measure_singleport_tb.v -- MEASURED-RTL cross-check, SINGLE-FIRE-PORT build.
//
// Drives the as-shipped single-fire-port appointment queue (src/pifo.v, one pop
// per cycle) with N=4 disjoint-owned appointments ALL DUE THE SAME CYCLE (key=5),
// then pops the head whenever it is due (tb >= head_key) exactly as pe_soc_mt.v
// does. It RECORDS, per appointment, the cycle it actually fires and prints the
// per-appointment response-time jitter  (fire_cycle - due_key).
//
// Expected (and the point of the RTA single-port term): the one port serializes
// the 4 due-same-cycle appointments over 4 consecutive cycles, so the measured
// jitter is {0,1,2,3} and the WORST is 3 cycles -- strictly inside the proven
// QF=13-cycle bound (temporal_isolation_z3.py / multicert). Contrast with the
// multi-apply port (eval/multiapply/pifo_ma_unit_tb.v) where all 4 fire the SAME
// cycle => measured worst jitter == 0 (zero cross-thread fire blocking).
//
//   iverilog -g2012 -o x.vvp formal/rta/measure_singleport_tb.v src/pifo.v ; vvp x.vvp
`timescale 1ns/1ps
module tb;
  reg clock=0, clear=1, pop=0, insert=0;
  reg [31:0] ins_key=0, tb=0;
  reg [15:0] ins_mask=0, ins_values=0;
  reg [1:0]  ins_mode=0, ins_kind=0;
  wire head_valid, any_valid, free_found, next_head_valid;
  wire [31:0] head_key, next_head_key;
  wire [15:0] head_mask, head_values;
  wire [1:0]  head_mode, head_kind;

  pifo u(.ins_kind(ins_kind),.ins_mode(ins_mode),.ins_values(ins_values),
    .ins_mask(ins_mask),.clear(clear),.clock(clock),.ins_key(ins_key),
    .pop(pop),.insert(insert),.head_valid(head_valid),.head_key(head_key),
    .head_mask(head_mask),.head_values(head_values),.head_mode(head_mode),
    .head_kind(head_kind),.any_valid(any_valid),.free_found(free_found),
    .next_head_key(next_head_key),.next_head_valid(next_head_valid));

  always #5 clock=~clock;

  task ins(input [31:0] k, input [15:0] m, input [15:0] v); begin
    @(negedge clock); insert=1; ins_key=k; ins_mask=m; ins_values=v; ins_kind=0; ins_mode=0;
    @(negedge clock); insert=0; end endtask

  integer i, fired, worst;
  reg [31:0] fire_cycle [0:3];     // tb at which each pin's appointment fired
  reg        got [0:3];
  localparam DUE = 5;

  initial begin
    for (i=0;i<4;i=i+1) begin fire_cycle[i]=0; got[i]=0; end
    @(negedge clock); clear=0;
    // 4 disjoint appointments, all DUE at key=5 (one pin each: 0,1,2,3)
    ins(DUE,16'h01,16'h01); ins(DUE,16'h02,16'h02);
    ins(DUE,16'h04,16'h04); ins(DUE,16'h08,16'h08);
    fired = 0; worst = 0;
    for (i=0;i<16;i=i+1) begin
      @(negedge clock);
      // pe_soc_mt.v fire rule: pop the head when the time base has reached it.
      pop = head_valid && (tb >= head_key);
      if (pop) begin
        // record which pin this head drives and when it fired
        if (head_mask[0] && !got[0]) begin fire_cycle[0]=tb; got[0]=1; end
        if (head_mask[1] && !got[1]) begin fire_cycle[1]=tb; got[1]=1; end
        if (head_mask[2] && !got[2]) begin fire_cycle[2]=tb; got[2]=1; end
        if (head_mask[3] && !got[3]) begin fire_cycle[3]=tb; got[3]=1; end
        fired = fired + 1;
      end
      @(posedge clock);
      tb = tb + 1;
    end
    $display("SINGLE-PORT measured response times (due key = %0d):", DUE);
    for (i=0;i<4;i=i+1) begin
      $display("  pin%0d: fired at tb=%0d  jitter=%0d cycles", i, fire_cycle[i], fire_cycle[i]-DUE);
      if ((fire_cycle[i]-DUE) > worst) worst = fire_cycle[i]-DUE;
    end
    $display("SINGLE-PORT worst measured fire jitter = %0d cycles (proven bound QF=13)", worst);
    $finish;
  end
endmodule
