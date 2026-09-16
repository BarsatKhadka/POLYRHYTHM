/*
 * Blackbox stub for the IHP 512x16 single-port SRAM.
 *
 * The vendor's behavioural model (libs.ref/sg13cmos5l_sram/verilog/) contains
 * `specify` blocks with $setuphold, which Yosys cannot parse. For synthesis and
 * place-and-route the macro only needs its ports -- the real timing comes from
 * the .lib and the real geometry from the .lef. Use the vendor model for
 * behavioural/gate-level simulation instead.
 */

`default_nettype none

/* verilator lint_off UNDRIVEN */
/* verilator lint_off UNUSEDSIGNAL */
(* blackbox *)
module RM_IHPSG13_1P_512x16_c2_bm_bist (
    input  wire        A_CLK,
    input  wire        A_MEN,
    input  wire        A_WEN,
    input  wire        A_REN,
    input  wire [8:0]  A_ADDR,
    input  wire [15:0] A_DIN,
    input  wire        A_DLY,
    output wire [15:0] A_DOUT,
    input  wire [15:0] A_BM,
    input  wire        A_BIST_CLK,
    input  wire        A_BIST_EN,
    input  wire        A_BIST_MEN,
    input  wire        A_BIST_WEN,
    input  wire        A_BIST_REN,
    input  wire [8:0]  A_BIST_ADDR,
    input  wire [15:0] A_BIST_DIN,
    input  wire [15:0] A_BIST_BM
);
endmodule
/* verilator lint_on UNDRIVEN */
/* verilator lint_on UNUSEDSIGNAL */
