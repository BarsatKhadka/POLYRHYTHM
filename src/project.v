/*
 * PE-Chip -- Phase 2: on-chip memory.
 * 512 x 32 IHP SRAM (2 KB) wired to the tile pins.
 * SPDX-License-Identifier: Apache-2.0
 */
`default_nettype none
module tt_um_barsat_pe_chip (
    input  wire [7:0] ui_in,  output wire [7:0] uo_out,
    input  wire [7:0] uio_in, output wire [7:0] uio_out, output wire [7:0] uio_oe,
    input  wire ena, input wire clk, input wire rst_n
);
  sram_test sram_test_i (
      .clk(clk), .rst_n(rst_n), .ui_in(ui_in),
      .wr_en(uio_in[0]), .is_data(uio_in[1]), .dout(uo_out));
  assign uio_out = 8'b0;
  assign uio_oe  = 8'b0;
  wire _unused = &{ena, uio_in[7:2], 1'b0};
endmodule
