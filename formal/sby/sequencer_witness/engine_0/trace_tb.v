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
  reg [0:0] PI_q_empty;
  reg [15:0] PI_pin_in;
  wire [0:0] PI_clock = clock;
  reg [31:0] PI_instr;
  reg [0:0] PI_clear;
  reg [15:0] PI_rx_data;
  reg [0:0] PI_q_ready;
  sequencer_fv UUT (
    .q_empty(PI_q_empty),
    .pin_in(PI_pin_in),
    .clock(PI_clock),
    .instr(PI_instr),
    .clear(PI_clear),
    .rx_data(PI_rx_data),
    .q_ready(PI_q_ready)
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
    // UUT.$auto$async2sync.\cc:107:execute$443  = 1'b0;
    // UUT.$auto$async2sync.\cc:116:execute$447  = 1'b1;
    // UUT.$auto$async2sync.\cc:116:execute$453  = 1'b1;
    UUT.dut._53 = 1'b1;

    // state 0
    PI_q_empty = 1'b0;
    PI_pin_in = 16'b1000000000000000;
    PI_instr = 32'b00011111000000000000000000000000;
    PI_clear = 1'b0;
    PI_rx_data = 16'b0000000000000000;
    PI_q_ready = 1'b0;
  end
  always @(posedge clock) begin
    // state 1
    if (cycle == 0) begin
      PI_q_empty <= 1'b0;
      PI_pin_in <= 16'b1000000000000000;
      PI_instr <= 32'b00011111000000000000000000000000;
      PI_clear <= 1'b0;
      PI_rx_data <= 16'b0000000000000000;
      PI_q_ready <= 1'b0;
    end

    genclock <= cycle < 1;
    cycle <= cycle + 1;
  end
endmodule
