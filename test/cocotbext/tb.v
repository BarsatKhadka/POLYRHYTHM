`default_nettype none
`timescale 1ns / 1ps

/* E11 cocotbext harness wrapper.
 *
 * This wrapper exists ONLY to work around an Icarus Verilog limitation: Icarus
 * cannot register a value-change (edge) callback on a single BIT-SELECT of a
 * vector net (e.g. uo_out[0]) -- it reports
 *   "sorry: I cannot callback values on type code=37".
 * cocotbext-uart's UartSink uses `FallingEdge(line)` to self-synchronise to the
 * UART start bit, so it needs the output as a SCALAR net. We therefore mirror
 * the protocol output bits to scalar wires below and point the third-party
 * decoders at those.
 *
 * The DUT (src/pe_soc.v and module tt_um_barsat_pe_chip) is INSTANTIATED HERE
 * UNMODIFIED -- not one line of it changes. This file adds no logic to the
 * device; the continuous assigns are passive taps for the external oracles. */
module tb ();
  reg clk;
  reg rst_n;
  reg ena;
  reg [7:0] ui_in;
  reg [7:0] uio_in;
  wire [7:0] uo_out;
  wire [7:0] uio_out;
  wire [7:0] uio_oe;

  tt_um_barsat_pe_chip user_project (
      .ui_in  (ui_in),
      .uo_out (uo_out),
      .uio_in (uio_in),
      .uio_out(uio_out),
      .uio_oe (uio_oe),
      .ena    (ena),
      .clk    (clk),
      .rst_n  (rst_n)
  );

  // Scalar mirrors of the protocol output pins so Icarus can place edge
  // callbacks on them (passive taps only -- they drive nothing in the DUT).
  wire uart_tx = uo_out[0];   // UART-TX line (cocotbext-uart UartSink attaches here)
  wire uo0 = uo_out[0];
  wire uo1 = uo_out[1];
endmodule
