/*
 * PE-Chip -- protocol emulator ASIC
 * Phase 1: a UART transmitter, 115200 baud at a 50 MHz clock.
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module tt_um_barsat_pe_chip (
    input  wire [7:0] ui_in,    // data byte to transmit
    output wire [7:0] uo_out,   // [0] = tx, [1] = busy
    input  wire [7:0] uio_in,   // [0] = send strobe
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,      // 50 MHz
    input  wire       rst_n     // active LOW
);

  wire tx, busy;

  // Hardcaml's Reg_spec uses an active-high clear; TT gives active-low reset.
  uart_tx uart_tx_i (
      .clock (clk),
      .clear (~rst_n),
      .send  (uio_in[0]),
      .data  (ui_in),
      .tx    (tx),
      .busy  (busy)
  );

  assign uo_out  = {6'b0, busy, tx};

  // uio pins are all inputs here (oe = 0), so uio_in[0] can drive `send`.
  assign uio_out = 8'b0;
  assign uio_oe  = 8'b0;

  wire _unused = &{ena, uio_in[7:1], 1'b0};

endmodule
