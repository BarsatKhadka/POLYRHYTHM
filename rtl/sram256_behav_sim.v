// Behavioural model of the IHP 1P 256x32 SRAM for functional sim: registered
// (1-cycle latency) single-port RAM, matching the real macro's A_REN/A_DOUT timing.
`default_nettype none
module RM_IHPSG13_1P_256x32_c2_bm_bist (
    input  wire        A_CLK, input wire A_MEN, input wire A_WEN, input wire A_REN,
    input  wire [7:0]  A_ADDR, input wire [31:0] A_DIN, input wire A_DLY,
    output reg  [31:0] A_DOUT, input wire [31:0] A_BM,
    input  wire A_BIST_CLK, input wire A_BIST_EN, input wire A_BIST_MEN,
    input  wire A_BIST_WEN, input wire A_BIST_REN, input wire [7:0] A_BIST_ADDR,
    input  wire [31:0] A_BIST_DIN, input wire [31:0] A_BIST_BM
);
  reg [31:0] mem [0:255];
  integer ii;
  initial begin A_DOUT = 32'd0; for (ii = 0; ii < 256; ii = ii + 1) mem[ii] = 32'd0; end
  always @(posedge A_CLK) begin
    if (A_MEN) begin
      if (A_WEN) mem[A_ADDR] <= (mem[A_ADDR] & ~A_BM) | (A_DIN & A_BM);
      if (A_REN) A_DOUT <= mem[A_ADDR];
    end
  end
endmodule
`default_nettype wire
