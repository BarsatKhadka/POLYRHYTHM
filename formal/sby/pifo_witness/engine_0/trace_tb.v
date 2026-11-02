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
  reg [0:0] PI_clear;
  reg [15:0] PI_ins_values;
  reg [1:0] PI_ins_kind;
  reg [0:0] PI_insert;
  wire [0:0] PI_clock = clock;
  reg [31:0] PI_ins_key;
  reg [1:0] PI_ins_mode;
  reg [15:0] PI_ins_mask;
  reg [0:0] PI_pop;
  pifo_fv UUT (
    .clear(PI_clear),
    .ins_values(PI_ins_values),
    .ins_kind(PI_ins_kind),
    .insert(PI_insert),
    .clock(PI_clock),
    .ins_key(PI_ins_key),
    .ins_mode(PI_ins_mode),
    .ins_mask(PI_ins_mask),
    .pop(PI_pop)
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
    // UUT.$auto$async2sync.\cc:116:execute$1127  = 1'b1;
    // UUT.$auto$async2sync.\cc:116:execute$1133  = 1'b1;
    // UUT.$auto$async2sync.\cc:116:execute$1139  = 1'b1;
    // UUT.$auto$async2sync.\cc:116:execute$1145  = 1'b1;
    UUT._witness_.anyinit_procdff_1013 = 1'b1;
    UUT._witness_.anyinit_procdff_1014 = 1'b0;
    UUT._witness_.anyinit_procdff_1015 = 1'b1;
    UUT._witness_.anyinit_procdff_1016 = 1'b0;
    UUT._witness_.anyinit_procdff_1017 = 5'b10000;
    UUT._witness_.anyinit_procdff_1018 = 1'b0;
    UUT._witness_.anyinit_procdff_1019 = 1'b0;
    UUT._witness_.anyinit_procdff_1020 = 1'b0;
    UUT._witness_.anyinit_procdff_1021 = 5'b10000;
    UUT.dut._117 = 1'b1;
    UUT.dut._121 = 1'b1;
    UUT.dut._126 = 1'b1;
    UUT.dut._131 = 1'b1;
    UUT.dut._136 = 1'b1;
    UUT.dut._141 = 1'b1;
    UUT.dut._146 = 1'b1;
    UUT.dut._151 = 1'b1;
    UUT.dut._156 = 1'b1;
    UUT.dut._161 = 1'b1;
    UUT.dut._166 = 1'b1;
    UUT.dut._171 = 1'b1;
    UUT.dut._176 = 1'b1;
    UUT.dut._181 = 1'b1;
    UUT.dut._186 = 1'b1;
    UUT.dut._191 = 1'b1;
    UUT.dut._388 = 32'b10000000000000000000000000000000;
    UUT.dut._391 = 32'b00000000000000000000000000000010;
    UUT.dut._400 = 32'b10000000000000000000000000000001;
    UUT.dut._403 = 32'b10000000000000000000000000000000;
    UUT.dut._420 = 32'b10000000000000000000000000000000;
    UUT.dut._423 = 32'b00000000000000000000000000000001;
    UUT.dut._432 = 32'b10000000000000000000000000000000;
    UUT.dut._435 = 32'b00000000000000000000000000000001;
    UUT.dut._460 = 32'b10000000000000000000000000000000;
    UUT.dut._463 = 32'b00000000000000000000000000000001;
    UUT.dut._472 = 32'b00000000000000000000000000000000;
    UUT.dut._475 = 32'b00000000000000000000000000000001;
    UUT.dut._492 = 32'b10000000000000000000000000000000;
    UUT.dut._495 = 32'b00000000000000000000000000000001;
    UUT.dut._504 = 32'b10000000000000000000000000000001;
    UUT.dut._507 = 32'b10000000000000000000000000000000;
    UUT.f_past_valid = 1'b0;

    // state 0
    PI_clear = 1'b1;
    PI_ins_values = 16'b0000000000000000;
    PI_ins_kind = 2'b00;
    PI_insert = 1'b0;
    PI_ins_key = 32'b11110011100000111111111111111111;
    PI_ins_mode = 2'b00;
    PI_ins_mask = 16'b0000000000000000;
    PI_pop = 1'b0;
  end
  always @(posedge clock) begin
    // state 1
    if (cycle == 0) begin
      PI_clear <= 1'b1;
      PI_ins_values <= 16'b0000000000000000;
      PI_ins_kind <= 2'b00;
      PI_insert <= 1'b0;
      PI_ins_key <= 32'b11110011100000111111111111111111;
      PI_ins_mode <= 2'b00;
      PI_ins_mask <= 16'b0000000000000000;
      PI_pop <= 1'b0;
    end

    genclock <= cycle < 1;
    cycle <= cycle + 1;
  end
endmodule
