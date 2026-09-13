/*
 * PE-Chip -- protocol emulator ASIC
 * Phase 1 bring-up: expose the Hardcaml counter on the dedicated outputs.
 * SPDX-License-Identifier: Apache-2.0
 */

`default_nettype none

module tt_um_barsat_pe_chip (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (1 = drive, 0 = high-Z)
    input  wire       ena,      // always 1 when powered
    input  wire       clk,      // clock
    input  wire       rst_n     // reset, ACTIVE LOW
);

  // Hardcaml's Reg_spec uses an active-high clear, TT gives active-low reset.
  counter counter_i (
      .clock (clk),
      .clear (~rst_n),
      .count (uo_out)
  );

  // Bidirectional pins unused for now: park them as inputs (oe = 0).
  assign uio_out = 8'b0;
  assign uio_oe  = 8'b0;

  // Silence linter warnings for genuinely unused inputs.
  wire _unused = &{ena, ui_in, uio_in, 1'b0};

endmodule
