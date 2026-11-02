`ifndef VERILATOR
module testbench;
  reg [4095:0] vcdfile;
  reg clock;
`else
module testbench(input clock, output reg genclock);
  initial genclock = 1;
`endif
  reg genclock = 1;
  reg [31:0] cycle = 0;
  reg [31:0] PI_ins_key;
  reg [0:0] PI_clear;
  reg [0:0] PI_pop;
  reg [15:0] PI_ins_mask;
  wire [0:0] PI_clock = clock;
  reg [1:0] PI_ins_mode;
  reg [1:0] PI_ins_kind;
  reg [0:0] PI_insert;
  reg [15:0] PI_ins_values;
  pifo_fv UUT (
    .ins_key(PI_ins_key),
    .clear(PI_clear),
    .pop(PI_pop),
    .ins_mask(PI_ins_mask),
    .clock(PI_clock),
    .ins_mode(PI_ins_mode),
    .ins_kind(PI_ins_kind),
    .insert(PI_insert),
    .ins_values(PI_ins_values)
  );
`ifndef VERILATOR
  initial begin
    if ($value$plusargs("vcd=%s", vcdfile)) begin
      $dumpfile(vcdfile);
      $dumpvars(0, testbench);
    end
    #5 clock = 0;
    while (genclock) begin
      #5 clock = 0;
      #5 clock = 1;
    end
  end
`endif
  initial begin
`ifndef VERILATOR
    #1;
`endif
    // UUT.$auto$async2sync.\cc:116:execute$1229  = 1'b1;
    // UUT.$auto$async2sync.\cc:116:execute$1235  = 1'b1;
    // UUT.$auto$async2sync.\cc:116:execute$1241  = 1'b1;
    // UUT.$auto$async2sync.\cc:116:execute$1247  = 1'b1;
    UUT._witness_.anyinit_procdff_1108 = 1'b1;
    UUT._witness_.anyinit_procdff_1109 = 1'b0;
    UUT._witness_.anyinit_procdff_1110 = 1'b1;
    UUT._witness_.anyinit_procdff_1111 = 1'b0;
    UUT._witness_.anyinit_procdff_1112 = 5'b10000;
    UUT._witness_.anyinit_procdff_1113 = 1'b0;
    UUT._witness_.anyinit_procdff_1114 = 1'b0;
    UUT._witness_.anyinit_procdff_1115 = 1'b0;
    UUT._witness_.anyinit_procdff_1116 = 5'b10000;
    UUT.dut._124 = 1'b1;
    UUT.dut._128 = 1'b1;
    UUT.dut._133 = 1'b1;
    UUT.dut._138 = 1'b1;
    UUT.dut._143 = 1'b1;
    UUT.dut._148 = 1'b1;
    UUT.dut._153 = 1'b1;
    UUT.dut._158 = 1'b1;
    UUT.dut._163 = 1'b1;
    UUT.dut._168 = 1'b1;
    UUT.dut._173 = 1'b1;
    UUT.dut._178 = 1'b1;
    UUT.dut._183 = 1'b1;
    UUT.dut._188 = 1'b1;
    UUT.dut._193 = 1'b1;
    UUT.dut._198 = 1'b1;
    UUT.dut._394 = 1'b1;
    UUT.dut._398 = 4'b0000;
    UUT.dut._413 = 32'b00000000100000000000000000000000;
    UUT.dut._416 = 32'b00000000000000000000000000000001;
    UUT.dut._437 = 32'b10000000000000000000000000000000;
    UUT.dut._440 = 32'b00000000000000000001000000000000;
    UUT.dut._469 = 32'b10000000000000000000000000000001;
    UUT.dut._472 = 32'b10000000000000000000000000000000;
    UUT.dut._493 = 32'b11000000000000000000000000000000;
    UUT.dut._496 = 32'b10000000000000000000000000000001;
    UUT.dut._533 = 32'b10000000000000000000000000000001;
    UUT.dut._536 = 32'b10000000000000000000000000000000;
    UUT.dut._557 = 32'b11000000000000000000000000000000;
    UUT.dut._560 = 32'b10000000000000000000000000000001;
    UUT.dut._589 = 32'b11000000000000000000000000000000;
    UUT.dut._592 = 32'b10000000000000000000000000000001;
    UUT.dut._613 = 32'b11000000000000000000000000000001;
    UUT.dut._616 = 32'b11000000000000000000000000000000;
    UUT.f_past_valid = 1'b0;

    // state 0
    PI_ins_key = 32'b00000000000000000000000000000000;
    PI_clear = 1'b1;
    PI_pop = 1'b0;
    PI_ins_mask = 16'b0000000000000000;
    PI_ins_mode = 2'b00;
    PI_ins_kind = 2'b00;
    PI_insert = 1'b0;
    PI_ins_values = 16'b0000000000000000;
  end
  always @(posedge clock) begin
    // state 1
    if (cycle == 0) begin
      PI_ins_key <= 32'b00000000000000000000000000000000;
      PI_clear <= 1'b1;
      PI_pop <= 1'b0;
      PI_ins_mask <= 16'b0000000000000000;
      PI_ins_mode <= 2'b00;
      PI_ins_kind <= 2'b00;
      PI_insert <= 1'b0;
      PI_ins_values <= 16'b0000000000000000;
    end

    genclock <= cycle < 1;
    cycle <= cycle + 1;
  end
endmodule
