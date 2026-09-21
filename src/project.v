/* PE-Chip -- sequencer area measurement. SPDX-License-Identifier: Apache-2.0 */
`default_nettype none
module tt_um_barsat_pe_chip (
    input  wire [7:0] ui_in,  output wire [7:0] uo_out,
    input  wire [7:0] uio_in, output wire [7:0] uio_out, output wire [7:0] uio_oe,
    input  wire ena, input wire clk, input wire rst_n
);
  wire [8:0]  pc;
  wire [15:0] q_delta;
  wire [3:0]  q_pin;
  wire [1:0]  q_value;
  wire [31:0] shifter;
  wire q_write, q_chain, stalled;

  sequencer seq_i (
      .clock(clk), .clear(~rst_n),
      .instr({ui_in, uio_in, ui_in, uio_in}),   // stand-in for the SRAM fetch
      .pin_in({uio_in, ui_in}),
      .q_ready(1'b1), .q_empty(1'b1),
      .pc(pc), .q_write(q_write), .q_delta(q_delta), .q_pin(q_pin),
      .q_value(q_value), .q_chain(q_chain), .stalled(stalled), .shifter(shifter));

  assign uo_out  = {q_write, q_chain, stalled, q_value, q_pin[2:0]} ^ q_delta[7:0] ^ shifter[7:0] ^ {pc[6:0],1'b0};
  assign uio_out = 8'b0;
  assign uio_oe  = 8'b0;
  wire _unused = &{ena, pc[8:7], q_pin[3], q_delta[15:8], shifter[31:8], 1'b0};
endmodule
