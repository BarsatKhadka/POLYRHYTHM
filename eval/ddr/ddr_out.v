/* ddr_out.v -- ENABLER (B): DDR output stage for half-cycle (10 ns @ 50 MHz) pin
 * resolution, WITHOUT changing the 50 MHz submission clock.
 *
 * WHY. 10BASE-T Manchester half-bit = 50 ns. At the 50 MHz submission clock
 * (1 tick = 20 ns) that is 2.5 ticks -- NOT integer, so a posedge-only output
 * register cannot place a half-bit edge. A DDR (dual-data-rate) output register
 * emits one sub-sample on the clock HIGH phase and another on the LOW phase, so
 * the pin can transition at the posedge (t = k*20 ns) OR at the negedge
 * (t = k*20 ns + T_high). With a 50% duty clock T_high = 10 ns, giving an
 * EFFECTIVE 10 ns output grid => 50 ns half-bit = exactly 5 half-ticks, at 50 MHz.
 *
 * MODEL. Textbook ODDR: one flop captures the pin level for the FIRST (high) half
 * of the cycle on the posedge, a second captures the SECOND (low) half on the
 * negedge; an output mux selects by the live clock phase. The appointment engine
 * drives (d_hi, d_lo) = the pin level for each 10 ns half-cycle; a transition
 * placed mid-cycle (d_hi != d_lo) is exactly "an appointment firing on the
 * half-cycle", selected by one appointment half-phase bit.
 *
 * DUTY-CYCLE HONESTY. The negedge-fired edge lands at t = k*20 ns + T_high, i.e.
 * at the clock's HIGH time, not necessarily 10 ns. If the duty cycle is D, the
 * half-tick error the downstream RP2040 sees is (D - 0.5)*20 ns. The companion
 * testbench ddr_duty_tb.v sweeps D and measures this directly.
 *
 * This is an ADDITIVE evaluation variant. It does not touch any frozen src file.
 * SPDX-License-Identifier: Apache-2.0 */
`default_nettype none
module ddr_out (
    input  wire clk,
    input  wire rst_n,
    input  wire d_hi,   // pin level for the HIGH half-cycle (posedge .. negedge)
    input  wire d_lo,   // pin level for the LOW  half-cycle (negedge .. next posedge)
    output wire q
);
  reg a;   // high-phase sub-sample, captured on posedge
  reg b;   // low-phase  sub-sample, captured on negedge
  always @(posedge clk) a <= rst_n ? d_hi : 1'b0;
  always @(negedge clk) b <= rst_n ? d_lo : 1'b0;
  // live-phase select: during clk high present a, during clk low present b
  assign q = clk ? a : b;
endmodule
`default_nettype wire
