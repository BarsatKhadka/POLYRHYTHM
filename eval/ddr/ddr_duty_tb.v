/* ddr_duty_tb.v -- ENABLER (B) duty-cycle characterization of the DDR output stage.
 *
 * Generates a 50 MHz (20 ns) clock with a CONFIGURABLE high time (+THIGH_PS, in ps)
 * so the duty cycle D = THIGH/20ns can be swept, drives the DDR output stage with a
 * fixed scenario that fires a posedge-aligned RISING edge and, one cycle later, a
 * negedge-aligned (half-cycle) FALLING edge, and measures the ACTUAL output edge
 * times. The falling edge lands at its cycle's posedge + T_high, so
 *    T_high = (t_fall - t_rise) - 20 ns   (t_rise, t_fall one cycle apart)
 * is the negedge-fired edge offset -- exactly the clock high time. It reports the
 * half-tick error vs the ideal 10 ns. This is the honest duty-cycle number: the
 * downstream RP2040 sees the negedge-fired edge shifted by (D - 0.5)*20 ns.
 *
 *   iverilog -g2012 -o /tmp/ddr_duty.vvp eval/ddr/ddr_duty_tb.v eval/ddr/ddr_out.v
 *   vvp /tmp/ddr_duty.vvp +THIGH_PS=10000   # 50% duty -> 10.000 ns half-tick
 * SPDX-License-Identifier: Apache-2.0 */
`timescale 1ns/1ps
module ddr_duty_tb;
  reg        clk = 0, rst_n = 0;
  reg        d_hi = 0, d_lo = 0;
  wire       q;
  real       thigh_ns, tlow_ns;
  integer    thigh_ps;

  ddr_out dut (.clk(clk), .rst_n(rst_n), .d_hi(d_hi), .d_lo(d_lo), .q(q));

  // configurable-duty 20 ns clock (starts high at t=0)
  initial begin
    if (!$value$plusargs("THIGH_PS=%d", thigh_ps)) thigh_ps = 10000; // default 50%
    thigh_ns = thigh_ps / 1000.0;
    tlow_ns  = 20.0 - thigh_ns;
    forever begin clk = 1; #(thigh_ns); clk = 0; #(tlow_ns); end
  end

  // first rising / first falling edge of q, captured only once armed (after reset settles)
  real    t_rise, t_fall;
  integer saw_rise, saw_fall, armed;
  initial begin saw_rise = 0; saw_fall = 0; armed = 0; end
  always @(posedge q) if (armed && !saw_rise) begin t_rise = $realtime; saw_rise = 1; end
  always @(negedge q) if (armed && saw_rise && !saw_fall) begin t_fall = $realtime; saw_fall = 1; end

  initial begin
    rst_n = 0; d_hi = 0; d_lo = 0;
    @(negedge clk); @(negedge clk); rst_n = 1;
    repeat (3) @(negedge clk);             // let a,b settle to 0, q clean low
    armed = 1;                             // only intended edges are caught from here
    @(negedge clk); d_hi = 1; d_lo = 1;   // -> next cycle q high all cycle (posedge-aligned RISE)
    @(negedge clk); d_hi = 1; d_lo = 0;   // -> following cycle q high-half then low-half (negedge-aligned FALL)
    @(negedge clk); d_hi = 0; d_lo = 0;   // idle
    repeat (6) @(negedge clk);

    begin : report
      real thigh_meas, err, duty_pct;
      thigh_meas = (t_fall - t_rise);  // posedge rise -> negedge fall, same cycle = T_high
      err = thigh_meas - 10.0;
      duty_pct = (thigh_ns / 20.0) * 100.0;
      $display("DDR_DUTY duty=%0.1f%% T_high_cfg=%0.3fns  t_rise(posedge)=%0.3fns  t_fall(negedge)=%0.3fns  measured_half_tick=%0.3fns  err_vs_10ns=%+0.3fns",
               duty_pct, thigh_ns, t_rise, t_fall, thigh_meas, err);
    end
    $finish;
  end

  initial begin #10000; $display("DDR_DUTY FAIL: timeout"); $finish; end
endmodule
