// electrical_models.v -- reusable behavioral electrical models for gate/RTL sim.
// Checklist E14: open-drain with pull-up rise time, bus contention, Hi-Z as X.
//
// PE-Chip drives its pins push-pull today (src/pe_soc.v: uio_oe = 8'hFF), and the
// ISA already has a release value (lib/isa/isa.ml: Low=0, High=1, HiZ=2). These
// models let a whole-chip electrical test turn a RELEASED pin (open-drain) into a
// realistic analog-ish event in a purely digital simulator: a finite pull-up rise
// time, immediate low wins, bus contention flagged as an error, and undriven nets
// resolving to the pull-up value (open-drain) or X (push-pull, no keeper).
//
// Build/run with the self-checking testbench:
//   iverilog -g2012 -o /tmp/elec.vvp test/electrical/electrical_tb.v \
//            test/electrical/electrical_models.v && vvp /tmp/elec.vvp
//
// SPDX-License-Identifier: Apache-2.0
`default_nettype none
`timescale 1ns/1ps

// ---------------------------------------------------------------------------
// pullup_net -- an open-drain bus node with a resistive pull-up modelled as a
// FINITE RISE TIME.
//
//   * Drivers attach to the `line` inout (strong tristate assigns in the TB, or
//     the chip pin wrapped as `uio_oe[i] ? uio_out[i] : 1'bz`).
//   * A weak pull-up (weak1) holds an undriven line at 1 when HAS_PULLUP; any
//     strong driver (0 or 1) overrides it, so a driver pulling LOW wins at once.
//   * `level` is the resolved logic level with the pull-up's rise time applied:
//     release->high (0->1) is delayed by RISE, a low driver (1->0) is immediate.
//     This is the standard digital-sim trick -- net resolution itself is
//     instantaneous, so the rise time lives on an explicit delayed assign.
//   * Hi-Z handling: undriven with a pull-up reads 1; undriven WITHOUT a pull-up
//     (push-pull, HAS_PULLUP=0) reads X; contention (strong0 vs strong1) reads X.
// ---------------------------------------------------------------------------
module pullup_net #(
    parameter integer RISE       = 100,  // 0->1 rise time (release -> high), time units
    parameter integer HAS_PULLUP = 1     // 1: open-drain pull-up; 0: push-pull / no keeper
) (
    inout  wire line,    // physical bus node -- external drivers attach here
    output wire level    // resolved logic level, with finite rise time
);
  // Weak pull-up: an undriven open-drain line floats up to 1; a strong driver wins.
  // With HAS_PULLUP=0 we drive nothing (z), so an undriven push-pull node stays z.
  assign (weak1, weak0) line = (HAS_PULLUP != 0) ? 1'b1 : 1'bz;

  // Instantaneous resolved value of the net (strong driver beats the weak pull-up).
  //   0 / 1          -> that strong level
  //   z (no driver)  -> pull-up value (1) if any pull-up, else X (push-pull undriven)
  //   x (contention) -> X
  wire resolved = (line === 1'b0) ? 1'b0 :
                  (line === 1'b1) ? 1'b1 :
                  (line === 1'bz) ? ((HAS_PULLUP != 0) ? 1'b1 : 1'bx) :
                  /* 1'bx */        1'bx;

  // Finite rise time: #(rise, fall) -> 0->1 takes RISE, 1->0 is immediate.
  assign #(RISE, 0) level = resolved;
endmodule

// ---------------------------------------------------------------------------
// contention_detect -- real bus contention: two drivers driving OPPOSITE strong
// values (one 0, one 1) on the same net. Each driver is (oe, val); `contention`
// asserts while both are enabled with differing values. Wrapping the chip:
//   contention_detect cd(.drv_a_oe(uio_oe[i]), .drv_a_val(uio_out[i]),
//                        .drv_b_oe(ext_oe),    .drv_b_val(ext_val), ...);
// ---------------------------------------------------------------------------
module contention_detect (
    input  wire drv_a_oe,  input wire drv_a_val,
    input  wire drv_b_oe,  input wire drv_b_val,
    output wire contention
);
  assign contention = drv_a_oe & drv_b_oe & (drv_a_val ^ drv_b_val);
endmodule

`default_nettype wire
