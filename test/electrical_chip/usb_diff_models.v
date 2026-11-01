// usb_diff_models.v -- E14 (optional): a USB differential-pair line-state model.
//
// A push-pull D+/D- pair (unlike the open-drain I2C/1-Wire lines) carries USB
// signalling as a DIFFERENTIAL line state. This decoder resolves the pair into
// the four USB bus states (low-speed convention: idle J = D-, K = D+):
//
//     D+  D-   state
//     0   0    SE0  (single-ended zero -- end-of-packet / reset)
//     0   1    J    (low-speed idle / differential-1)
//     1   0    K    (differential-0)
//     1   1    SE1  (illegal single-ended one)
//
// `valid` is low when either leg is undriven (Hi-Z / x) -- the pair is only a
// meaningful line state when both legs are actually driven. Used by the
// whole-chip testbench to assert the real pe_soc's pins can present J/K/SE0.
//
// SPDX-License-Identifier: Apache-2.0
`default_nettype none
`timescale 1ns/1ps

module usb_diff_pair (
    input  wire dp,            // D+
    input  wire dm,            // D-
    output wire [1:0] state,   // {dp,dm}: 00 SE0, 01 J, 10 K, 11 SE1
    output wire valid          // both legs driven to a clean 0/1
);
  wire dp_ok = (dp === 1'b0) || (dp === 1'b1);
  wire dm_ok = (dm === 1'b0) || (dm === 1'b1);
  assign valid = dp_ok & dm_ok;
  assign state = {dp === 1'b1, dm === 1'b1};
endmodule

`default_nettype wire
