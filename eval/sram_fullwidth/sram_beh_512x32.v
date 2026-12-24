/* Behavioural model of the IHP RM_IHPSG13_1P_512x32_c2_bm_bist macro for
 * iverilog RTL simulation. The vendor behavioural model chains an unresolved
 * submodule (SRAM_1P_behavioral_bm_bist), and its synth blackbox has no storage;
 * this gives faithful storage + the macro's documented 1-CYCLE REGISTERED READ,
 * identical in timing to src/prog_mem_flop.v's `if (ren) dout <= mem[a]`, so the
 * two-phase fetch behaves the same. Port list matches src/prog_mem_sram.v's
 * instantiation exactly. Simulation-only; the real macro geometry/timing come
 * from the vendor .lef/.lib in the hardened flow. SPDX: Apache-2.0 */
`default_nettype none
module RM_IHPSG13_1P_512x32_c2_bm_bist (
    input  wire        A_CLK,
    input  wire        A_MEN,
    input  wire        A_WEN,
    input  wire        A_REN,
    input  wire [8:0]  A_ADDR,
    input  wire [31:0] A_DIN,
    input  wire        A_DLY,
    output reg  [31:0] A_DOUT,
    input  wire [31:0] A_BM,
    input  wire        A_BIST_CLK,
    input  wire        A_BIST_EN,
    input  wire        A_BIST_MEN,
    input  wire        A_BIST_WEN,
    input  wire        A_BIST_REN,
    input  wire [8:0]  A_BIST_ADDR,
    input  wire [31:0] A_BIST_DIN,
    input  wire [31:0] A_BIST_BM
);
  reg [31:0] mem [0:511];
`ifdef SIM
  integer ii; initial for (ii = 0; ii < 512; ii = ii + 1) mem[ii] = 32'd0;
`endif
  always @(posedge A_CLK) begin
    if (A_MEN) begin
      if (A_WEN) mem[A_ADDR] <= (A_DIN & A_BM) | (mem[A_ADDR] & ~A_BM);
      if (A_REN) A_DOUT      <= mem[A_ADDR];   // 1-cycle registered read
    end
  end
  wire _unused = &{A_DLY, A_BIST_CLK, A_BIST_EN, A_BIST_MEN, A_BIST_WEN,
                   A_BIST_REN, A_BIST_ADDR, A_BIST_DIN, A_BIST_BM, 1'b0};
endmodule
`default_nettype wire
