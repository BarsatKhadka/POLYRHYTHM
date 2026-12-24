`timescale 1ns/1ps
module tb;
  reg clock=0, clear=1, insert=0, fire=0;
  reg [31:0] ins_key=0, tb=0;
  reg [15:0] ins_mask=0, ins_values=0;
  reg [1:0] ins_mode=0, ins_kind=0;
  wire [31:0] tb_next = tb + 1;
  wire head_valid, any_valid, free_found, any_due, samp_fire;
  wire [31:0] head_key;
  wire [15:0] head_mask, head_values, fire_mask, fire_values, samp_mask;
  wire [1:0] head_mode, head_kind;
  wire [7:0] fire_oe_set, fire_oe_clr;
  pifo_ma u(.clock(clock),.clear(clear),.insert(insert),.ins_key(ins_key),
    .ins_mask(ins_mask),.ins_values(ins_values),.ins_mode(ins_mode),.ins_kind(ins_kind),
    .tb_next(tb_next),.fire(fire),.head_valid(head_valid),.head_key(head_key),
    .head_mask(head_mask),.head_values(head_values),.head_mode(head_mode),.head_kind(head_kind),
    .any_valid(any_valid),.free_found(free_found),.any_due(any_due),
    .fire_mask(fire_mask),.fire_values(fire_values),.fire_oe_set(fire_oe_set),
    .fire_oe_clr(fire_oe_clr),.samp_fire(samp_fire),.samp_mask(samp_mask));
  always #5 clock=~clock;
  task ins(input [31:0]k,input[15:0]m,input[15:0]v); begin
    @(negedge clock); insert=1; ins_key=k; ins_mask=m; ins_values=v; ins_kind=0; ins_mode=0;
    @(negedge clock); insert=0; end endtask
  integer i;
  initial begin
    @(negedge clock); clear=0;
    // 4 disjoint appointments all at key=5
    ins(5,16'h01,16'h01); ins(5,16'h02,16'h02); ins(5,16'h04,16'h04); ins(5,16'h08,16'h08);
    $display("after inserts: any_valid=%b head_key=%0d",any_valid,head_key);
    // advance tb; fire when due
    for(i=0;i<10;i=i+1) begin
      @(negedge clock);
      fire = any_due;   // SoC would gate with `started`
      $display("t=%0d tb=%0d any_due=%b fire=%b fire_mask=%04h any_valid=%b head_key=%0d",
               i,tb,any_due,fire,fire_mask,any_valid,head_key);
      @(posedge clock);
      tb = tb + 1;
    end
    $finish;
  end
endmodule
