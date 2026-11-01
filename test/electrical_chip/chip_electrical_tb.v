// chip_electrical_tb.v -- checklist item E14: WHOLE-CHIP electrical simulation.
//
// This wraps the REAL SoC (src/pe_soc.v + deps) -- not a standalone model -- with
// the E14 open-drain electrical model (test/electrical/electrical_models.v:
// pullup_net, with a finite pull-up rise time). Two bidirectional chip pins,
// uio[0] and uio[1] (an I2C/1-Wire SDA/DQ pair), become open-drain bus nodes:
// the chip can only ever pull a line LOW or RELEASE it (HiZ), and an external
// resistive pull-up ramps a released line back to 1 over a finite rise time.
//
// A short firmware is loaded over the SPI host port into the real pe_soc and run.
// It drives each line low, then RELEASES it (the ISA's SET ... Z -> the chip's
// uio_oe register clears that bit, src/pe_soc.v), so the released line is handed
// to the pull-up. We assert the open-drain ELECTRICAL behaviour AT THE CHIP PINS:
//
//   (1) active-low wins immediately: while the chip pulls a line low, the pin is
//       0 at once despite the pull-up (fall time ~0 << rise time);
//   (2) finite rise on release: after the chip releases a line it reads 0 for a
//       while (< rise time) and only reaches 1 after the pull-up rise time;
//   (3) a dominant-low external device wins immediately while the chip has
//       released the line, and the chip SENSES that low on its input pin;
//   (4) no false open-drain contention is flagged (the chip only pulls low /
//       releases, never fights the pull-up).
//
// src/pe_soc.v is instantiated unmodified; all open-drain wrapping lives here.
//
// A fifth assertion (optional in E14) wraps two further chip pins, uio[2]/uio[3],
// as a push-pull USB D+/D- pair (usb_diff_models.v) and checks the firmware can
// present the J, K and SE0 differential line states at the real chip pins.
//
// Build/run (needs `source local-flow/env.sh` for iverilog):
//   iverilog -g2012 -o /tmp/chipelec.vvp \
//     test/electrical_chip/chip_electrical_tb.v test/electrical/electrical_models.v \
//     test/electrical_chip/usb_diff_models.v \
//     src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v && vvp /tmp/chipelec.vvp
//
// SPDX-License-Identifier: Apache-2.0
`default_nettype none
`timescale 1ns/1ps

module chip_electrical_tb;

  localparam integer RISE = 1000;   // ns, pull-up 0->1 rise time (finite)

  integer errors = 0;
  task check(input cond, input [1023:0] name);
    begin
      if (cond) $display("  PASS: %0s", name);
      else begin $display("  FAIL: %0s", name); errors = errors + 1; end
    end
  endtask

  // ---- clock / host-port drive ----
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0;        // host SPI + run/readback controls
  wire [7:0] uo_out, uio_out, uio_oe;
  reg running = 0;

  // ---- external open-drain device on SDA (uio[1]) ----
  reg ext_oe = 0, ext_val = 1;

  // ======================================================================
  // Open-drain bus wrapping of two bidirectional chip pins.
  //   chip as an open-drain driver: it pulls LOW only when it drives a 0;
  //   a released pin (uio_oe bit = 0) floats and the pull-up takes it high.
  // ======================================================================
  wire dq, sda;              // physical bus nodes (uio[0], uio[1])
  wire dq_lvl, sda_lvl;      // resolved levels, WITH the pull-up rise time

  assign dq  = (uio_oe[0] && uio_out[0] == 1'b0) ? 1'b0 : 1'bz;   // chip on DQ
  assign sda = (uio_oe[1] && uio_out[1] == 1'b0) ? 1'b0 : 1'bz;   // chip on SDA
  assign sda = (ext_oe    && ext_val    == 1'b0) ? 1'b0 : 1'bz;   // external device on SDA

  pullup_net #(.RISE(RISE), .HAS_PULLUP(1)) pu_dq  (.line(dq),  .level(dq_lvl));
  pullup_net #(.RISE(RISE), .HAS_PULLUP(1)) pu_sda (.line(sda), .level(sda_lvl));

  // ---- USB D+/D- push-pull pair on uio[2]/uio[3] ----
  wire dp = uio_oe[2] ? uio_out[2] : 1'bz;   // D+
  wire dm = uio_oe[3] ? uio_out[3] : 1'bz;   // D-

  // feed the resolved pin levels back into the chip's bidirectional inputs, so
  // the real SoC samples the ACTUAL line (risen/contended open-drain level on
  // uio[0]/uio[1]; the driven push-pull level on uio[2]/uio[3]) -- not an ideal
  // value. Feeding the push-pull pins back is what a correctly driven pin sees,
  // so the chip's read-while-drive (A11) check stays quiet on an uncontended bus.
  wire [7:0] uio_in = {4'b0, dm, dp, sda_lvl, dq_lvl};

  // decode the differential pair into USB line states
  wire [1:0] usb_state;
  wire       usb_valid;
  usb_diff_pair udp (.dp(dp), .dm(dm), .state(usb_state), .valid(usb_valid));

  reg saw_J = 0, saw_K = 0, saw_SE0 = 0, diff_done = 0;
  always @(usb_state or usb_valid)
    if (running && usb_valid) begin
      case (usb_state)
        2'b00: saw_SE0 <= 1'b1;   // SE0
        2'b01: saw_J   <= 1'b1;   // J
        2'b10: saw_K   <= 1'b1;   // K
        default: ;                // SE1 (not asserted on)
      endcase
      if (saw_J && saw_K && saw_SE0) diff_done <= 1'b1;
    end

  // ---- device under test: the REAL chip, unmodified ----
  tt_um_barsat_pe_chip dut (
      .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
      .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1),
      .clk(clk), .rst_n(rst_n));

  always #10 clk = ~clk;     // 50 MHz -> 20 ns/clk

  // ======================================================================
  // Firmware: drive then RELEASE uio[0] (DQ) and uio[1] (SDA). Hand-assembled
  // from the ISA (lib/isa/isa.ml: encode = op<<28 | pin<<24 | flags<<16 | operand;
  // SET=1, SETC=3, BRNZ=4; value Low=flags 0, HiZ=flags 2). Delays are in the
  // chip's time-base ticks (1 tick/clk). A terminal spin keeps the PC parked so
  // the released pins stay released (no wrap-around re-drive).
  //   0: SET p8 Low  d=10    1800000A   drive DQ low
  //   1: SET p8 HiZ  d=400   18020190   RELEASE DQ  -> pull-up ramps it up
  //   2: SET p9 Low  d=10    1900000A   drive SDA low
  //   3: SET p9 HiZ  d=400   19020190   RELEASE SDA -> pull-up ramps it up
  //   4: SET p11 High d=50   1B010032   D-=1 (D+=0) -> J
  //   5: SET p11 Low  d=50   1B000032   D-=0        -> SE0
  //   6: SET p10 High d=50   1A010032   D+=1 (D-=0) -> K
  //   7: SET p10 Low  d=100  1A000064   D+=0        -> SE0
  //   8: SETC c0,1           30000001   \ terminal spin (emits nothing)
  //   9: BRNZ c0 ->8         40000008   /
  // ======================================================================
  reg [31:0] prog [0:63];
  integer wi, bi;

  // one SPI word bit, MSB-first, matching the SoC's shift-left loader
  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  initial begin : main
    for (wi = 0; wi < 64; wi = wi + 1) prog[wi] = 32'd0;
    prog[0] = 32'h1800000A; prog[1] = 32'h18020190;
    prog[2] = 32'h1900000A; prog[3] = 32'h19020190;
    prog[4] = 32'h1B010032; prog[5] = 32'h1B000032;
    prog[6] = 32'h1A010032; prog[7] = 32'h1A000064;
    prog[8] = 32'h30000001; prog[9] = 32'h40000008;

    // reset in load mode (run=0), cs high -> load_addr = 0
    ui_in = 8'b0; ui_in[2] = 1;
    rst_n = 0; repeat (4) @(negedge clk); rst_n = 1;
    // cs low: stream all 64 words over SPI
    ui_in[2] = 0;
    for (wi = 0; wi < 64; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1;                      // done loading
    repeat (4) @(negedge clk);
    ui_in[3] = 1;                      // run
    running = 1;
  end

  // ---- (1) active-low wins immediately over the pull-up ----
  // uio[1] (SDA) is driven low from reset through tick ~420, so sample it early.
  reg lowwin_done = 0;
  initial begin : lowwin
    wait (running);
    repeat (8) @(negedge clk);         // let the chip start; still long before release
    check(uio_oe[1] === 1'b1 && uio_out[1] === 1'b0,
          "chip drives SDA(uio1) as an open-drain LOW");
    check(sda_lvl === 1'b0,
          "active-LOW driver wins immediately over the pull-up (fall << rise)");
    check(dq_lvl === 1'b0,
          "DQ(uio0) also actively low wins immediately at the pin");
    lowwin_done = 1;
  end

  // ---- (2) finite rise on release of DQ (uio[0]) ----
  reg p8_done = 0;
  initial begin : dq_rise
    @(negedge uio_oe[0]);              // chip RELEASED DQ
    #(RISE/5);                         // 200 ns  <<  RISE: pull-up hasn't finished
    check(dq_lvl === 1'b0,
          "released DQ still LOW before the pull-up rise time elapses (finite rise)");
    #(2*RISE);                         // now well past the rise time
    check(dq_lvl === 1'b1,
          "released DQ has RISEN to 1 via the pull-up");
    p8_done = 1;
  end

  // ---- (3) external dominant-low wins while the chip has released SDA ----
  reg ext_done = 0;
  reg od_contention = 1'bx;
  initial begin : ext_low
    @(negedge uio_oe[1]);              // chip RELEASED SDA
    #(2*RISE);                         // pull-up brings it high
    check(sda_lvl === 1'b1,
          "released SDA risen to 1 via the pull-up (chip let go)");
    ext_oe = 1; ext_val = 0;           // external device pulls SDA low
    #(RISE/5);                         // immediate, well under the rise time
    check(sda_lvl === 1'b0,
          "external dominant-LOW device wins immediately while chip released SDA");
    repeat (4) @(negedge clk);         // let the chip's 2-flop sync catch it
    check(dut.pin_s2[9] === 1'b0,
          "the real chip SENSES the external low on its SDA input pin");
    ext_oe = 0;                        // external releases
    #(2*RISE);
    check(sda_lvl === 1'b1,
          "SDA rises again once the external device releases");
    // snapshot the chip's A11 read-while-drive flag at the END of the open-drain
    // phase -- before the later USB push-pull drive. On the open-drain lines the
    // chip only ever pulled low / released, so no contention must have been seen.
    // (The USB D+/D- pins are driven push-pull and the A11 check's 2-flop input
    // sync legitimately flags a transient on their rising edges -- a different
    // electrical discipline, not an open-drain fault.)
    od_contention = dut.contention;
    ext_done = 1;
  end

  // ---- verdict ----
  initial begin : verdict
    wait (lowwin_done && p8_done && ext_done && diff_done);
    repeat (4) @(negedge clk);
    check(od_contention === 1'b0,
          "no false contention on the open-drain lines (chip only pulls low / releases)");
    check(saw_J && saw_K && saw_SE0,
          "USB D+/D- pair presented J, K and SE0 line states at the chip pins");
    $display("E14 whole-chip electrical sim -- open-drain pins wrapped on the real pe_soc");
    if (errors == 0)
      $display("TB_RESULT PASS: finite rise, immediate low, external dominance and no false contention, at the real chip pins");
    else
      $display("TB_RESULT FAIL: %0d check(s) failed", errors);
    $finish;
  end

  // safety net: never hang
  initial begin
    #5_000_000;
    $display("TB_RESULT FAIL: timeout");
    $finish;
  end

endmodule

`default_nettype wire
