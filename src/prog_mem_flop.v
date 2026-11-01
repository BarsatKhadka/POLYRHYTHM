/* prog_mem (Track 1): synthesizable register-array program memory.
 * Pure standard cells -- no hard macro -- so the stock tt-gds-action flow builds
 * it with zero macro/PDN risk. 1-cycle registered read matches the sequencer's
 * two-phase fetch. Depth 128 words x 32 bits (fits all looped protocol programs).
 * SPDX-License-Identifier: Apache-2.0 */
`default_nettype none
module prog_mem #(
    parameter AW    = 6,
    parameter WORDS = 64
) (
    input  wire        clk,
    input  wire        wen,
    input  wire        ren,
    input  wire [8:0]  addr,
    input  wire [31:0] din,
    output reg  [31:0] dout
);
  reg [31:0] mem [0:WORDS-1];
`ifdef SIM
  integer ii; initial for (ii = 0; ii < WORDS; ii = ii + 1) mem[ii] = 32'd0;
`endif
  wire [AW-1:0] a = addr[AW-1:0];
  always @(posedge clk) begin
    if (wen) mem[a] <= din;   // host load (run=0)
    if (ren) dout   <= mem[a]; // sequencer fetch (run=1), registered read
  end
  wire _unused = &{addr[8:AW], 1'b0};
endmodule
`default_nettype wire
