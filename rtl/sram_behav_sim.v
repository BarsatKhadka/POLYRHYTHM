// Behavioral model of the IHP 1P 512x32 SRAM for functional sim: a registered
// (1-cycle latency) single-port RAM, matching the real macro's A_REN/A_DOUT
// timing. Faithful to the macro's read latency (the point under test).
`default_nettype none
module RM_IHPSG13_1P_512x32_c2_bm_bist (
    input  wire        A_CLK, input wire A_MEN, input wire A_WEN, input wire A_REN,
    input  wire [8:0]  A_ADDR, input wire [31:0] A_DIN, input wire A_DLY,
    output reg  [31:0] A_DOUT, input wire [31:0] A_BM,
    input  wire A_BIST_CLK, input wire A_BIST_EN, input wire A_BIST_MEN,
    input  wire A_BIST_WEN, input wire A_BIST_REN, input wire [8:0] A_BIST_ADDR,
    input  wire [31:0] A_BIST_DIN, input wire [31:0] A_BIST_BM
);
  reg [31:0] mem [0:511];
  integer ii;
  initial for (ii = 0; ii < 512; ii = ii + 1) mem[ii] = 32'd0;  // loader zeroes unused memory
  always @(posedge A_CLK) begin
    if (A_MEN) begin
      if (A_WEN) mem[A_ADDR] <= (mem[A_ADDR] & ~A_BM) | (A_DIN & A_BM);
      if (A_REN) A_DOUT <= mem[A_ADDR];   // registered read: 1-cycle latency
    end
  end
endmodule
