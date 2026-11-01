// cov_tb.v -- E17 RTL coverage driver (line + toggle) for the generated PE-Chip RTL.
//
// Self-contained Verilog-2012 testbench with NO cross-module hierarchical
// references, so it compiles cleanly under `verilator --binary --timing`.
// It loads a sequence of small programs over the SPI host port (identical
// protocol to rtl/pe_soc_setm_tb.v / pe_soc_wrap_tb.v), runs each, and resets
// between them. A single run accumulates coverage across the whole opcode mix:
//
//   prog1  LOAD / SET-cfg0 (dir) / SET-cfg1 (width) / SHIFT (MSB- and LSB-first) / SET HiZ
//   prog2  SETC c0+c1 / BRNZ c0+c1 (taken + fall-through)
//   prog3  BRPIN level match (taken) + mismatch (fall-through)   [queue-empty sync path]
//   prog4  WAITPIN stall (now++ while waiting) then release      [driven pin flips mid-run]
//   prog5  SETM DRIVE + SETM HiZ + later-wins overlap (A2)       [atomic masked write + oe]
//   prog6  queue fill past 16 slots -> free_found=0 stall + drain/recover
//   prog7  wrap-region fire (appt key > 2^16) + late fire (overdue, tb_diff!=0)  (A1)
//   prog8  undefined opcodes (0x8, 0xF) -> decoder default branch, instr[31] toggle
//
// Build/run is driven by run_cov.sh.  `+define+SIM` zeroes prog_mem at t=0.
`timescale 1ns/1ps
`default_nettype none
module cov_tb;
  reg clk = 0, rst_n = 0, ena = 1;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, k;

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(ena), .clk(clk), .rst_n(rst_n));

  always #10 clk = ~clk;

  // instruction encoder: [31:28]op [27:24]pin [23:16]flags [15:0]operand
  function [31:0] enc(input [3:0] op, input [3:0] pin, input [7:0] fl, input [15:0] opd);
    enc = {op, pin, fl, opd};
  endfunction

  // program image + length, filled per-section
  reg [31:0] prog [0:63];
  integer    nw;

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  task do_reset; begin
    ui_in = 8'b0; ui_in[2] = 1; rst_n = 0;      // cs high while in reset
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;  // release, cs low to load
  end endtask

  // reset -> clock the program in over SPI -> assert run -> let it execute
  task load_run(input integer ncyc); begin
    do_reset;
    for (wi = 0; wi < nw; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);    // cs high, stop loading
    ui_in[3] = 1;                               // run
    repeat (ncyc) @(negedge clk);
    ui_in[3] = 0;
  end endtask

  initial begin
    uio_in = 8'b0;

    // ---- prog1: LOAD / SET-cfg (dir+width) / SHIFT both directions / SET HiZ ----
    prog[0]  = enc(4'h1, 4'h0, 8'h80, 16'h0001); // SET cfg0 op!=0 -> msb_first=1
    prog[1]  = enc(4'h1, 4'h1, 8'h80, 16'h0005); // SET cfg1 -> shiftw=5
    prog[2]  = enc(4'h0, 4'h0, 8'h00, 16'h00B3); // LOAD 0xB3
    prog[3]  = enc(4'h2, 4'h8, 8'h00, 16'h0001); // SHIFT p8 (MSB-first, w=5)
    prog[4]  = enc(4'h2, 4'h9, 8'h00, 16'h0001); // SHIFT p9
    prog[5]  = enc(4'h2, 4'hA, 8'h00, 16'h0001); // SHIFT p10
    prog[6]  = enc(4'h1, 4'h0, 8'h80, 16'h0000); // SET cfg0 op==0 -> msb_first=0
    prog[7]  = enc(4'h1, 4'h1, 8'h80, 16'h0000); // SET cfg1 -> shiftw=0 (=>eff 8)
    prog[8]  = enc(4'h0, 4'h0, 8'h00, 16'h0055); // LOAD 0x55
    prog[9]  = enc(4'h2, 4'hB, 8'h00, 16'h0001); // SHIFT p11 (LSB-first)
    prog[10] = enc(4'h2, 4'hC, 8'h00, 16'h0001); // SHIFT p12
    prog[11] = enc(4'h1, 4'hD, 8'h02, 16'h0001); // SET p13 HiZ (release)
    prog[12] = enc(4'h0, 4'h0, 8'h00, 16'h0000); // LOAD 0 (filler)
    nw = 13; load_run(400);

    // ---- prog2: SETC c0/c1 + BRNZ c0/c1 (taken repeatedly + fall-through) ----
    prog[0] = enc(4'h3, 4'h0, 8'h00, 16'h0002); // SETC c0, 2
    prog[1] = enc(4'h3, 4'h0, 8'h04, 16'h0002); // SETC c1, 2
    prog[2] = enc(4'h1, 4'h8, 8'h01, 16'h0002); // SET p8 High d2  (c0 loop body)
    prog[3] = enc(4'h4, 4'h0, 8'h00, 16'h0002); // BRNZ c0, ->2
    prog[4] = enc(4'h1, 4'h9, 8'h00, 16'h0002); // SET p9 Low d2   (c1 loop body)
    prog[5] = enc(4'h4, 4'h0, 8'h04, 16'h0004); // BRNZ c1, ->4
    prog[6] = enc(4'h0, 4'h0, 8'h00, 16'h0000); // LOAD 0
    nw = 7; load_run(400);

    // ---- prog3: BRPIN taken (level match) + fall-through (mismatch) ----
    uio_in = 8'b0; uio_in[0] = 1; uio_in[1] = 0; // pin8=1, pin9=0
    prog[0] = enc(4'h5, 4'h8, 8'h01, 16'h0003); // BRPIN p8 lvl1 ->3  (match -> taken)
    prog[1] = enc(4'h1, 4'hC, 8'h01, 16'h0001); // SET p12 High (skipped)
    prog[2] = enc(4'h0, 4'h0, 8'h00, 16'h0000); // LOAD 0
    prog[3] = enc(4'h5, 4'h9, 8'h01, 16'h0006); // BRPIN p9 lvl1 ->6  (mismatch -> fall)
    prog[4] = enc(4'h1, 4'hD, 8'h01, 16'h0001); // SET p13 High (executed)
    prog[5] = enc(4'h0, 4'h0, 8'h00, 16'h0000); // LOAD 0
    prog[6] = enc(4'h0, 4'h0, 8'h00, 16'h0000); // LOAD 0
    nw = 7; load_run(200);
    uio_in = 8'b0;

    // ---- prog4: WAITPIN stall (now++ while waiting) then release ----
    uio_in = 8'b0;                               // pin10=uio_in[2]=0 -> keep waiting
    prog[0] = enc(4'h6, 4'hA, 8'h01, 16'h0000);  // WAITPIN p10 lvl1
    prog[1] = enc(4'h1, 4'hB, 8'h01, 16'h0001);  // SET p11 High d1 (post-wait)
    prog[2] = enc(4'h0, 4'h0, 8'h00, 16'h0000);  // LOAD 0
    nw = 3;
    do_reset;
    for (wi = 0; wi < nw; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);
    ui_in[3] = 1;                                // run: WAITPIN stalls, now ticks up
    repeat (60) @(negedge clk);
    uio_in[2] = 1;                               // pin10 high -> release the wait
    repeat (60) @(negedge clk);
    ui_in[3] = 0; uio_in = 8'b0;

    // ---- prog5: SETM DRIVE + SETM HiZ + later-wins overlap (A2) ----
    prog[0] = enc(4'h0, 4'h0, 8'h00, 16'h000A); // LOAD 0x000A
    prog[1] = enc(4'h7, 4'h0, 8'h00, 16'h000F); // SETM mask 0x000F DRIVE
    prog[2] = enc(4'h7, 4'h0, 8'h02, 16'h0100); // SETM mask 0x0100 HIZ (release uio0)
    prog[3] = enc(4'h1, 4'h7, 8'h00, 16'h00C8); // SET p7 Low [200] (advance cursor)
    prog[4] = enc(4'h0, 4'h0, 8'h00, 16'h0003); // LOAD 0x0003
    prog[5] = enc(4'h7, 4'h0, 8'h00, 16'h0003); // SETM 0x0003 DRIVE (issued first)
    prog[6] = enc(4'h0, 4'h0, 8'h00, 16'h0000); // LOAD 0
    prog[7] = enc(4'h7, 4'h0, 8'h00, 16'h0002); // SETM 0x0002 DRIVE (later-wins pin1)
    prog[8] = enc(4'h0, 4'h0, 8'h00, 16'h0000); // LOAD 0
    nw = 9; load_run(500);

    // ---- prog6: fill the 16-slot PIFO past full -> free_found=0 stall + drain ----
    // 20 SETs each delay 500: keys 0,500,...; insertion outruns draining so all
    // 16 slots fill and later inserts stall (free_found=0) until appts fire & free.
    for (k = 0; k < 20; k = k + 1)
      prog[k] = enc(4'h1, k[3:0], 8'h01, 16'd500); // SET p(k%16) High d500
    prog[20] = enc(4'h0, 4'h0, 8'h00, 16'h0000);
    nw = 21; load_run(26000);

    // ---- prog7: wrap-region fires + high time-base bits (A1 wrap-safe) ----
    // 20 appointments at keys 0,65535,131070,... climb now/tb past 2^20 (every key
    // beyond the old 16-bit horizon), exercising the signed wrap-safe "due" compare
    // and toggling the low 21 bits of now/tb/head_key/ins_key. Insertion outruns
    // draining so the 16-slot PIFO also overflows (free_found=0); later same-region
    // pops fire overdue (tb_diff!=0 -> late sticky flag).
    for (k = 0; k < 20; k = k + 1)
      prog[k] = enc(4'h1, 4'h0, (k[0] ? 8'h01 : 8'h00), 16'hFFFF); // SET p0 H/L d65535
    prog[20] = enc(4'h0, 4'h0, 8'h00, 16'h0000);                   // LOAD 0 (filler)
    nw = 21; load_run(1320000);

    // ---- prog8: undefined opcodes -> decoder default branch, instr[31] toggle ----
    prog[0] = enc(4'hF, 4'h5, 8'h55, 16'hA5A5); // op 0xF (undefined) -> default pc++
    prog[1] = enc(4'h8, 4'hA, 8'hAA, 16'h5A5A); // op 0x8 (undefined) -> default pc++
    prog[2] = enc(4'h0, 4'h0, 8'h00, 16'h0000); // LOAD 0
    nw = 3; load_run(100);

    // ---- prog9: MSB-first SHIFT across frame widths 1..16 ----
    // Each SHIFT selects shift-mux arm (width-1); sweeping widths covers every
    // bit-select arm of the sequencer's MSB-first shift multiplexer (_580_ casez).
    prog[0] = enc(4'h1, 4'h0, 8'h80, 16'h0001); // SET cfg0 -> msb_first=1
    prog[1] = enc(4'h0, 4'h0, 8'h00, 16'hFFFF); // LOAD 0xFFFF
    for (k = 1; k <= 16; k = k + 1) begin
      prog[2*k]   = enc(4'h1, 4'h1, 8'h80, k[15:0]); // SET cfg1 -> shiftw=k
      prog[2*k+1] = enc(4'h2, 4'h8, 8'h00, 16'h0001);// SHIFT p8
    end
    nw = 34; load_run(400);

    // ---- prog10: MSB-first SHIFT across frame widths 17..32 ----
    // width 32 -> msb_idx 31 -> the mux default arm. Covers the remaining arms.
    prog[0] = enc(4'h1, 4'h0, 8'h80, 16'h0001); // SET cfg0 -> msb_first=1
    prog[1] = enc(4'h0, 4'h0, 8'h00, 16'hFFFF); // LOAD 0xFFFF
    for (k = 0; k < 16; k = k + 1) begin
      prog[2+2*k] = enc(4'h1, 4'h1, 8'h80, (17+k));  // SET cfg1 -> shiftw=17..32
      prog[3+2*k] = enc(4'h2, 4'h8, 8'h00, 16'h0001);// SHIFT p8
    end
    nw = 34; load_run(400);

    // ---- prog11: SETM mask/mode/chain breadth + uio_oe release/re-own ----
    // Full 0xFFFF mask (all q_mask bits), chain bit, reserved drive modes 01/11
    // (q_mode[0]), and a HIZ-then-DRIVE pair on the uio half to toggle every
    // uio_oe bit 1->0 then 0->1.
    prog[0] = enc(4'h0, 4'h0, 8'h00, 16'hFFFF); // LOAD 0xFFFF (SETM staged values)
    prog[1] = enc(4'h7, 4'h0, 8'h08, 16'hFFFF); // SETM mask 0xFFFF DRIVE {chain}
    prog[2] = enc(4'h0, 4'h0, 8'h00, 16'h0000); // LOAD 0
    prog[3] = enc(4'h7, 4'h0, 8'h02, 16'hFF00); // SETM mask 0xFF00 HIZ  (uio_oe 1->0)
    prog[4] = enc(4'h7, 4'h0, 8'h00, 16'hFF00); // SETM mask 0xFF00 DRIVE(uio_oe 0->1)
    prog[5] = enc(4'h7, 4'h0, 8'h01, 16'h0001); // SETM mode 01 (reserved) -> q_mode[0]
    prog[6] = enc(4'h7, 4'h0, 8'h03, 16'h0002); // SETM mode 11 (reserved) -> q_mode[0]
    prog[7] = enc(4'h1, 4'h2, 8'h09, 16'h0001); // SET p2 High {chain} -> q_chain=1
    prog[8] = enc(4'h0, 4'h0, 8'h00, 16'h0000); // LOAD 0
    nw = 9; load_run(300);

    // ---- prog12: pc[8] -- branch to a target >= 256 so pc's top bit sets ----
    uio_in = 8'b0; uio_in[0] = 1;                 // pin8 = 1 (level match)
    prog[0] = enc(4'h5, 4'h8, 8'h01, 16'h0100);   // BRPIN p8 lvl1 -> target 0x100 (256)
    prog[1] = enc(4'h0, 4'h0, 8'h00, 16'h0000);   // LOAD 0 (at pc 256 reads mem[0]=this)
    nw = 2; load_run(60);
    uio_in = 8'b0;

    // ---- input-pin + ena toggle burst: toggle every ui_in/uio_in net bit and
    //      ena (all are observe-only / tied in this design, but must toggle). ----
    do_reset;
    ena = 1'b0; uio_in = 8'hFF; ui_in[7:4] = 4'hF; repeat (3) @(negedge clk);
    ena = 1'b1; uio_in = 8'h00; ui_in[7:4] = 4'h0; repeat (3) @(negedge clk);

    $display("TB_RESULT PASS: cov_tb completed all coverage programs");
    $finish;
  end
endmodule
`default_nettype wire
