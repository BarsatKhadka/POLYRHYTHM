// seq_features_tb.v -- targeted oracle for the E16 mutation sweep. The committed
// whole-chip testbenches never exercise several sequencer FEATURES, so mutations
// in that logic survived. This TB drives them on the real integrated SoC:
//
//   Phase 1  MSB-first SHIFT with a COUNTER-1 loop:
//     SET cfg0=1 (MSB-first), SET cfg1=8 (frame width), then shift a byte out of
//     pin0 MSB-first using a BRNZ loop on COUNTER 1 (not 0). Exercises the shift
//     datapath (eff_w / msb_idx / msb_bit / shift_out / width_mask / shifter_next),
//     the cfg0/cfg1 decode, and the ctr_b select + decrement. 0xB2 emitted
//     MSB-first reads back (sample order) as 0x4D; LSB-first would give 0xB2, so
//     the check is sensitive to the shift DIRECTION and width.
//
//   Phase 2  BRPIN: branch on an input pin level and emit a different byte for
//     each branch (exercises the BRPIN pin compare + taken/not-taken PC paths).
//
//   Phase 3  WAITPIN: block until an input pin goes high, then emit -- exercises
//     the WAITPIN pin compare, the sync gate and the now<-now+1 stall path.
//
// RTL oracle only (uses hierarchical dut signals); run with the same whole-chip
// source set as the other rtl/pe_soc_*_tb.v.
//   iverilog -g2012 -DSIM formal/mutation_sweep/seq_features_tb.v \
//     src/sequencer.v src/pifo.v src/pe_soc.v src/prog_mem_flop.v
`timescale 1ns/1ps
module seq_features_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, k, errors = 0;
  reg [7:0] rx;

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  reg [31:0] prog [0:15];
  integer PROGN;
  // free-running run-mode cycle counter (independent of dut.tb, which only starts
  // once an appointment is queued -- WAITPIN stalls BEFORE queuing anything).
  reg [31:0] cyc;
  integer first_p0;
  always @(posedge clk) begin
    if (!ui_in[3]) begin cyc <= 0; end
    else begin
      cyc <= cyc + 1;
      if (uo_out[0] === 1'b1 && first_p0 < 0) first_p0 <= cyc;
    end
  end

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  // load prog[0..PROGN-1] then run; caller inspects outputs/dut state after.
  task load_and_run(input integer ncyc); begin
    ui_in = 8'b0; ui_in[2] = 1;                 // load mode, cs high
    rst_n = 0; repeat (4) @(negedge clk); rst_n = 1;
    ui_in[2] = 0;                               // cs low: start loading
    for (wi = 0; wi < PROGN; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);
    ui_in[3] = 1;                               // run
    repeat (ncyc) @(negedge clk);
  end endtask

  // --- Phase-1 receiver: sample uo_out[0] at the 8 data-bit centres. The emit
  //     uses the reprog cadence (bit period P=434, start edge then 8 shifts). ---
  reg samp_en;
  always @(posedge clk)
    if (dut.started && samp_en)
      for (k = 0; k < 8; k = k + 1)
        if (dut.tb == (434*(k+1) + 217)) rx[k] <= uo_out[0];

  // --- input-pin (pin6) stimulus, driven by the current phase during run mode.
  //     phase 1 = BRPIN: hold pin6 HIGH.  phase 2 = WAITPIN: pin6 low, rises at
  //     run-cycle 200.  phase 0 = unused.  (load_and_run clears ui_in while loading;
  //     this is the only driver of ui_in[6] during run, so there is no race.) ---
  reg [1:0] stim_phase;
  always @(posedge clk)
    if (ui_in[3]) begin
      if (stim_phase == 2'd1)      ui_in[6] <= 1'b1;
      else if (stim_phase == 2'd2) ui_in[6] <= (cyc >= 200) ? 1'b1 : 1'b0;
    end

  initial begin
    first_p0 = -1; cyc = 0; stim_phase = 2'd0;
    // ===================== Phase 1: MSB-first SHIFT, counter-1 loop ==========
    samp_en = 1; stim_phase = 2'd0; rx = 0;
    prog[0] = 32'h10800001;   // SET cfg0, 1      -> MSB-first (shiftw left at default 0)
    prog[1] = 32'h000000B2;   // LOAD 0xB2
    prog[2] = 32'h30040007;   // SETC c1, 7       (counter 1, 8 shifts via loop)
    prog[3] = 32'h100001B2;   // SET p0, Low [434]   start edge
    prog[4] = 32'h200001B2;   // SHIFT p0   [434]
    prog[5] = 32'h40040004;   // BRNZ c1, ->4     (loop on COUNTER 1)
    prog[6] = 32'h100101B2;   // SET p0, High [434]  stop/idle
    prog[7] = 32'h30000001;   // SETC c0,1
    prog[8] = 32'h40000007;   // BRNZ c0,->7  infinite spin (re-sets c0 each pass)
    PROGN = 9;
    load_and_run(7000);
    // MSB-first: sample order is bit7,bit6,...,bit0 -> assembling rx[k]=bit(7-k)
    // gives the bit-reversed byte. 0xB2 reversed = 0x4D.
    if (rx !== 8'h4D) begin
      errors = errors + 1;
      $display("  FAIL P1 MSB-first SHIFT: rx=0x%02X (expected 0x4D for 0xB2 MSB-first)", rx);
    end
    // the counter-1 loop must TERMINATE after 8 shifts and reach the stop bit, so
    // uo_out[0] idles HIGH; a broken ctr_b decrement loops forever (shifter drains
    // to 0, never reaches the stop) -> uo_out[0] ends low.
    if (uo_out[0] !== 1'b1) begin
      errors = errors + 1;
      $display("  FAIL P1 counter-1 loop did not terminate at stop bit: uo_out[0]=%b", uo_out[0]);
    end
    ui_in[3] = 0; repeat (4) @(negedge clk);     // stop before reload

    // ===================== Phase 2: BRPIN branch-on-pin =====================
    samp_en = 0; stim_phase = 2'd1; rx = 0;   // BRPIN: hold pin6 high
    prog[0] = 32'h00000005;   // LOAD 5   (filler, keeps acc defined)
    prog[1] = 32'h56010005;   // BRPIN p6, level=1, ->5   (taken when pin6==1)
    prog[2] = 32'h100000C8;   // (not-taken) SET p0, Low [200]
    prog[3] = 32'h30000001;   // SETC c0,1
    prog[4] = 32'h40000003;   // BRNZ c0,->3  not-taken INFINITE spin
    prog[5] = 32'h100100C8;   // (taken) SET p0, High [200]
    prog[6] = 32'h30000001;   // SETC c0,1
    prog[7] = 32'h40000006;   // BRNZ c0,->6  taken INFINITE spin
    PROGN = 8;
    load_and_run(1500);
    if (uo_out[0] !== 1'b1) begin
      errors = errors + 1;
      $display("  FAIL P2 BRPIN taken: uo_out[0]=%b (expected 1, pin6 was high)", uo_out[0]);
    end
    ui_in[3] = 0; repeat (4) @(negedge clk);

    // ===================== Phase 3: WAITPIN block-until-high =================
    samp_en = 0; stim_phase = 2'd2; first_p0 = -1;  // WAITPIN: pin6 rises at cyc>=200
    prog[0] = 32'h66010000;   // WAITPIN p6, level=1  (block until pin6 high)
    prog[1] = 32'h10010064;   // SET p0, High [100]
    prog[2] = 32'h30000001;   // SETC c0,1
    prog[3] = 32'h40000002;   // BRNZ c0,->2  INFINITE spin
    prog[4] = 32'h00000000;
    PROGN = 5;
    load_and_run(1500);
    // pin0 must be HIGH (the post-wait SET fired) AND it must have WAITED: p0 may
    // only rise after pin6 went high at run-cycle 200 (a non-stalling mutant would
    // fire far earlier, or -- if the stall corrupts `now` -- never fire at all).
    if (uo_out[0] !== 1'b1) begin
      errors = errors + 1;
      $display("  FAIL P3 WAITPIN: uo_out[0]=%b (expected 1 after pin6 rose)", uo_out[0]);
    end
    // The post-wait SET fires `now` ticks after the queue starts; because WAITPIN
    // advances `now` by +1 each stalled cycle, the fire time tracks the wait length
    // (pristine: p0 rises ~cyc 309). A corrupted stall increment (now-1 / now+2)
    // shifts this out of the tight window, so the now<-now+1 semantics are checked.
    if (first_p0 < 0 || first_p0 < 280 || first_p0 > 345) begin
      errors = errors + 1;
      $display("  FAIL P3 WAITPIN stall timing: p0 rose at cyc=%0d (expected ~309)", first_p0);
    end
    ui_in[3] = 0; repeat (4) @(negedge clk);

    // ===================== Phase 4: cfg1 FRAME WIDTH (MSB-first, width 4) =====
    samp_en = 1; stim_phase = 2'd0; rx = 0;
    prog[0] = 32'h10800001;   // SET cfg0, 1   MSB-first
    prog[1] = 32'h11800004;   // SET cfg1, 4   frame width 4  (exercises pin==1 decode)
    prog[2] = 32'h0000000A;   // LOAD 0xA  (0b1010)
    prog[3] = 32'h30000003;   // SETC c0, 3    (4 shifts)
    prog[4] = 32'h100001B2;   // SET p0, Low [434]  start
    prog[5] = 32'h200001B2;   // SHIFT p0 [434]
    prog[6] = 32'h40000005;   // BRNZ c0, ->5
    prog[7] = 32'h100101B2;   // SET p0, High [434] stop
    prog[8] = 32'h30000001;   // SETC c0,1
    prog[9] = 32'h40000008;   // BRNZ c0,->8 spin
    PROGN = 10;
    load_and_run(7000);
    // width-4 MSB-first of 0xA=1010 -> the 4 data samples are bits 3,2,1,0 = 1,0,1,0
    // (low nibble 0x5); samples 4..7 catch the stop bit (High) -> rx=0xF5. A broken
    // cfg1 decode leaves the width at the default 8 -> the 4 shifts read bits 7..4
    // of 0xA (=0000) -> rx=0xF0, so the width is observable.
    if (rx !== 8'hF5) begin
      errors = errors + 1;
      $display("  FAIL P4 cfg1 width-4 MSB-first: rx=0x%02X (expected 0xF5)", rx);
    end
    ui_in[3] = 0; repeat (4) @(negedge clk);

    // ===================== Phase 5: BRPIN NOT-taken branch ===================
    samp_en = 0; stim_phase = 2'd0; ui_in[6] = 1'b0;   // pin6 LOW -> BRPIN not taken
    prog[0] = 32'h00000005;   // LOAD 5
    prog[1] = 32'h56010005;   // BRPIN p6, level=1, ->5   (NOT taken: pin6==0)
    prog[2] = 32'h100100C8;   // (fall-through / not-taken) SET p0, High [200]
    prog[3] = 32'h30000001;   // SETC c0,1
    prog[4] = 32'h40000003;   // BRNZ c0,->3  infinite spin
    prog[5] = 32'h100000C8;   // (taken, must NOT run) SET p0, Low [200]
    prog[6] = 32'h30000001;   // SETC c0,1
    prog[7] = 32'h40000006;   // BRNZ c0,->6
    PROGN = 8;
    load_and_run(1500);
    // not-taken -> fall through to SET p0 High. A broken not-taken PC increment
    // (pc-1) hangs before the SET -> p0 never rises.
    if (uo_out[0] !== 1'b1) begin
      errors = errors + 1;
      $display("  FAIL P5 BRPIN not-taken fall-through: uo_out[0]=%b (expected 1)", uo_out[0]);
    end

    if (errors == 0)
      $display("TB_RESULT PASS: seq features -- MSB-first SHIFT(ctr1)=0x%02X, BRPIN taken, WAITPIN stalled (p0 rose at cyc=%0d)", 8'h4D, first_p0);
    else
      $display("TB_RESULT FAIL: seq features errors=%0d", errors);
    $finish;
  end
endmodule
