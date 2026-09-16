/*
 * Phase 2 test: does a 512x32 IHP SRAM macro place and route inside a TT tile?
 *
 * Minimal wrapper. Write a byte to an address, read it back.
 *   ui_in[7:0]   data / address (shared, muxed by uio_in[1])
 *   uio_in[0]    write enable
 *   uio_in[1]    0 = ui_in is address, 1 = ui_in is data
 *   uo_out[7:0]  low byte of the word read back
 */

`default_nettype none

module sram_test (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [7:0]  ui_in,
    input  wire        wr_en,
    input  wire        is_data,
    output wire [7:0]  dout
);

  reg [8:0]  addr;
  reg [31:0] din;

  always @(posedge clk) begin
    if (!rst_n) begin
      addr <= 9'd0;
      din  <= 32'd0;
    end else if (is_data) begin
      din  <= {24'd0, ui_in};
    end else begin
      addr <= {1'b0, ui_in};
    end
  end

  wire [31:0] sram_dout;

  RM_IHPSG13_1P_512x32_c2_bm_bist sram_i (
      .A_CLK       (clk),
      .A_MEN       (1'b1),          // memory enabled
      .A_WEN       (wr_en),         // write when asserted
      .A_REN       (~wr_en),        // read otherwise
      .A_ADDR      (addr),
      .A_DIN       (din),
      .A_DLY       (1'b0),
      .A_DOUT      (sram_dout),
      .A_BM        (32'hFFFF_FFFF),      // no bit masking: write all 16 bits
      // BIST unused -- tie off
      .A_BIST_CLK  (1'b0),
      .A_BIST_EN   (1'b0),
      .A_BIST_MEN  (1'b0),
      .A_BIST_WEN  (1'b0),
      .A_BIST_REN  (1'b0),
      .A_BIST_ADDR (9'd0),
      .A_BIST_DIN  (32'd0),
      .A_BIST_BM   (32'd0)
  );

  assign dout = sram_dout[7:0];

endmodule
