// electrical_tb.v -- self-checking testbench for the E14 electrical models.
// Exercises pullup_net and contention_detect directly and prints TB_RESULT.
//
// Build/run:
//   iverilog -g2012 -o /tmp/elec.vvp test/electrical/electrical_tb.v \
//            test/electrical/electrical_models.v && vvp /tmp/elec.vvp
//
// ---------------------------------------------------------------------------
// HOW THESE MODELS WRAP THE CHIP FOR A WHOLE-CHIP ELECTRICAL TEST (C3 / 1-Wire):
//
//   PE-Chip (src/pe_soc.v) drives pins push-pull: uio_oe is tied to 8'hFF and
//   uio_out carries the pin state. True open-drain protocols -- I2C (SCL/SDA) and
//   1-Wire (DQ) -- instead RELEASE the line (the ISA's HiZ value, isa.ml) and let
//   an external pull-up resistor pull it high. A future whole-chip electrical test
//   would wrap each bidirectional pin like this:
//
//       wire chip_oe  = uio_oe[i];              // 1 => chip drives
//       wire chip_val = uio_out[i];             // value when driving
//       // chip as an OPEN-DRAIN driver: only ever pulls low; HiZ => release
//       assign sda = (chip_oe && chip_val==1'b0) ? 1'b0 : 1'bz;
//       assign sda = (ext_oe  && ext_val ==1'b0) ? 1'b0 : 1'bz;   // the slave
//       pullup_net #(.RISE(I2C_TR)) pu_sda(.line(sda), .level(sda_lvl));
//       contention_detect cd(.drv_a_oe(chip_oe), .drv_a_val(chip_val),
//                            .drv_b_oe(ext_oe),  .drv_b_val(ext_val),
//                            .contention(sda_fight));
//
//   Then the I2C stress suite (C3) and a 1-Wire presence/reset test would sample
//   `sda_lvl`/`dq_lvl` -- which now RISE over RISE time after a release -- so
//   clock-stretch recovery, ACK/NACK hand-off and 1-Wire presence pulses are timed
//   realistically, and `sda_fight` catches a master+slave both driving at once.
// ---------------------------------------------------------------------------
`default_nettype none
`timescale 1ns/1ps

module electrical_tb;

  // --- device under test parameters ---
  localparam integer RISE_FAST = 100;    // ns, fast pull-up
  localparam integer RISE_SLOW = 1000;   // ns, slow (weak) pull-up

  integer errors = 0;

  task check(input cond, input [1023:0] name);
    begin
      if (cond) $display("  PASS: %0s", name);
      else begin $display("  FAIL: %0s", name); errors = errors + 1; end
    end
  endtask

  // =========================================================================
  // Net A: fast open-drain line with two attachable strong drivers.
  // =========================================================================
  reg a_oe = 0, a_val = 0;   // driver A (e.g. the chip)
  reg b_oe = 0, b_val = 0;   // driver B (e.g. an external device)

  wire od;                   // the physical bus node
  wire od_lvl;               // resolved level (with rise time)

  assign od = a_oe ? a_val : 1'bz;   // strong tristate driver A
  assign od = b_oe ? b_val : 1'bz;   // strong tristate driver B

  pullup_net #(.RISE(RISE_FAST), .HAS_PULLUP(1)) pu_a (.line(od), .level(od_lvl));

  wire cont;
  contention_detect cd_a (
      .drv_a_oe(a_oe), .drv_a_val(a_val),
      .drv_b_oe(b_oe), .drv_b_val(b_val),
      .contention(cont));

  // =========================================================================
  // Net B: SLOW open-drain line, single driver -- rise-time-matters test.
  // =========================================================================
  reg  s_oe = 0, s_val = 0;
  wire slow, slow_lvl;
  assign slow = s_oe ? s_val : 1'bz;
  pullup_net #(.RISE(RISE_SLOW), .HAS_PULLUP(1)) pu_s (.line(slow), .level(slow_lvl));

  // =========================================================================
  // Net C: push-pull node with NO pull-up -- undriven must read X.
  // =========================================================================
  wire pp, pp_lvl;
  pullup_net #(.RISE(RISE_FAST), .HAS_PULLUP(0)) pu_pp (.line(pp), .level(pp_lvl));

  initial begin
    $display("E14 electrical models -- self-checking testbench");

    // ---- (0) undriven open-drain reads 1; push-pull (no pull-up) reads X ----
    #200;
    check(od_lvl === 1'b1, "undriven open-drain line reads 1 (pull-up)");
    check(pp_lvl === 1'bx, "undriven push-pull line (no pull-up) reads X");

    // ---- (b) a driver pulling LOW wins immediately despite the pull-up ----
    a_oe = 1; a_val = 0;              // chip pulls SDA low
    #1;                              // one tick -- fall delay is 0
    check(od_lvl === 1'b0, "driving low is immediate (<<RISE) despite pull-up");

    // ---- (a) release: line rises to 1 only AFTER ~RISE, not instantly ----
    a_oe = 0;                        // release -> pull-up ramps 0->1 over RISE_FAST
    #(RISE_FAST/2);                  // sample mid-rise (50 ns < 100 ns)
    check(od_lvl === 1'b0, "released line still 0 before RISE elapses (finite rise)");
    #(RISE_FAST);                    // now well past RISE
    check(od_lvl === 1'b1, "released line has risen to 1 after RISE");

    // ---- (c) bus contention: two opposite strong drivers ----
    a_oe = 1; a_val = 0;             // driver A forces 0
    b_oe = 1; b_val = 1;             // driver B forces 1  -> fight
    #(RISE_FAST + 10);
    check(cont === 1'b1, "contention_detect fires on opposite strong drivers");
    check(od_lvl === 1'bx, "contended net resolves to X");
    // resolve the fight: both agree on 0 -> no contention
    b_val = 0;
    #5;
    check(cont === 1'b0, "contention clears when drivers agree");
    a_oe = 0; b_oe = 0;              // release both
    #(RISE_FAST + 10);

    // ---- (d) SLOW pull-up sampled too early reads 0, later reads 1 ----
    s_oe = 1; s_val = 0; #5;         // pull the slow line low
    check(slow_lvl === 1'b0, "slow line driven low");
    s_oe = 0;                        // release -> slow ramp (RISE_SLOW)
    #(RISE_SLOW/5);                  // 200 ns << 1000 ns : sampled TOO EARLY
    check(slow_lvl === 1'b0, "slow pull-up sampled too early reads 0 (rise time matters)");
    #(RISE_SLOW);                    // now past the slow rise
    check(slow_lvl === 1'b1, "slow pull-up eventually reaches 1");

    // ---- verdict ----
    if (errors == 0)
      $display("TB_RESULT PASS: open-drain rise time, immediate low, contention and Hi-Z=X all modelled");
    else
      $display("TB_RESULT FAIL: %0d check(s) failed", errors);
    $finish;
  end

  // safety net: never hang
  initial begin
    #1_000_000;
    $display("TB_RESULT FAIL: timeout");
    $finish;
  end

endmodule

`default_nettype wire
