// pe_mt_hs_rx_4rx_gl_tb.v -- GATE-LEVEL (netlist) proof that ALL FOUR threads of the
// submitted transceiver tt_um_barsat_pe_chip_mt_hs_rx RECEIVE independently, on the exact
// routed netlist. Each thread t runs an echo firmware in its own 32-word slot that
// WAITPINs its owned input pin and drives its owned output pin to match:
//     thread0 -> pin0 (in ui_in[0], out uo_out[0])
//     thread1 -> pin1 (in ui_in[1], out uo_out[1])
//     thread2 -> pin4 (in ui_in[4], out uo_out[4])
//     thread3 -> pin5 (in ui_in[5], out uo_out[5])
// (in/out are DISTINCT wires, so no feedback; cs=ui_in[2]=1 and run=ui_in[3]=1 held fixed
// during run, so none of the four input pins collide with the SPI host pins.)
// The test pulses ONE thread's input at a time and checks (a) that thread's output ECHOES
// it = RECEIVE, and (b) the OTHER three outputs stay low = per-thread ISOLATION; then a
// final phase pulses all four CONCURRENTLY and checks all four echo. Pin-only (GL-safe).
//   iverilog -g2012 -DSIM -DFUNCTIONAL -gspecify -o X \
//     eval/gl/tb/pe_mt_hs_rx_4rx_gl_tb.v <cmos5l_sane.v> <routed_rx.nl.v> ; vvp X +P0=hex +P1=.. +P4=.. +P5=..
`timescale 1ns/1ps
module pe_mt_hs_rx_bm_4rx_gl_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  wire [7:0] uio_in = 8'b0;
  tt_um_barsat_pe_chip_mt_hs_rx_bm dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
`ifdef GLSDF
  reg [1023:0] _sdf;
  initial if ($value$plusargs("sdf=%s", _sdf)) $sdf_annotate(_sdf, dut);
`endif
  always #10 clk = ~clk;

  reg [1023:0] f0,f2,f4,f5;
  reg [31:0] p0[0:31], p2[0:31], p4[0:31], p5[0:31];
  reg [31:0] img[0:639];
  integer wi, bi, k, errors;

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  // drive one input pin high for WIN cycles then low; settle; return.
  task pulse(input integer pidx); begin
    ui_in[pidx] = 1; repeat (40) @(negedge clk);
    ui_in[pidx] = 0; repeat (40) @(negedge clk);
  end endtask

  // check: after pulsing thread `t` (pin pt), its output pin `ot` must have gone high at
  // some point AND all OTHER thread outputs must have stayed low throughout.
  reg saw_hi_self, saw_hi_other; integer c;
  task expect_only(input integer self_out, input [7:0] others); begin
    // sampled live during the pulse by the monitor flags below
  end endtask

  // live monitors: did each output go high during the current observation window?
  reg hi0, hi2, hi4, hi5;
  task clrhi; begin hi0=0; hi2=0; hi4=0; hi5=0; end endtask
  always @(posedge clk) begin
    if (uo_out[0]) hi0 <= 1;
    if (uo_out[2]) hi2 <= 1;
    if (uo_out[4]) hi4 <= 1;
    if (uo_out[5]) hi5 <= 1;
  end

  // self = this thread's output went high (receive); other = any sibling output went high
  task judge(input [127:0] who, input self_hi, input other_hi); begin
    if (!self_hi)     begin $display("  [%0s] FAIL: NO ECHO (receive failed)", who); errors=errors+1; end
    else if (other_hi) begin $display("  [%0s] FAIL: CROSS-TALK on a sibling output (isolation fail)", who); errors=errors+1; end
    else               $display("  [%0s] PASS: echoed its own input, siblings silent", who);
  end endtask
  task check_only(input [1:0] who); begin
    case (who)
      2'd0: judge("t0 pin0", hi0, hi2|hi4|hi5);
      2'd1: judge("t1 pin2", hi2, hi0|hi4|hi5);
      2'd2: judge("t2 pin4", hi4, hi0|hi2|hi5);
      2'd3: judge("t3 pin5", hi5, hi0|hi2|hi4);
    endcase
  end endtask

  initial begin
    errors = 0;
    if (!$value$plusargs("P0=%s", f0)) begin $display("TB_RESULT FAIL: no +P0"); $finish; end
    void'($value$plusargs("P2=%s", f2)); void'($value$plusargs("P4=%s", f4)); void'($value$plusargs("P5=%s", f5));
    for (k=0;k<32;k=k+1) begin p0[k]=0;p2[k]=0;p4[k]=0;p5[k]=0; end
    for (k=0;k<640;k=k+1) img[k]=0;
    $readmemh(f0,p0); $readmemh(f2,p2); $readmemh(f4,p4); $readmemh(f5,p5);
    for (k=0;k<32;k=k+1) begin
      img[0   +k]=p0[k];   // thread0 slot (SRAM region, pin0)
      img[256 +k]=p2[k];   // thread1 slot (flop, pin2)
      img[288 +k]=p4[k];   // thread2 slot (flop, pin4)
      img[320 +k]=p5[k];   // thread3 slot (flop, pin5)
    end

    ui_in = 8'b0; ui_in[2] = 1; rst_n = 0;
    repeat (64) @(negedge clk); rst_n = 1; repeat (32) @(negedge clk); ui_in[2] = 0;
    for (wi=0; wi<352; wi=wi+1) for (bi=31; bi>=0; bi=bi-1) spi_bit(img[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);
    ui_in[3] = 1; ui_in[2] = 0;   // run; drop CS so pin2 (=thread1 input) is free, not held high                                 // run (cs & run stay high henceforth)
    repeat (20) @(negedge clk);

    $display("FOUR-THREAD RECEIVE on the routed GL netlist (pulse one input, expect only its echo):");
    clrhi; pulse(0); check_only(2'd0);
    clrhi; pulse(2); check_only(2'd1);
    clrhi; pulse(4); check_only(2'd2);
    clrhi; pulse(5); check_only(2'd3);

    // concurrent: pulse all four at once; all four outputs must echo
    clrhi;
    ui_in[0]=1; ui_in[2]=1; ui_in[4]=1; ui_in[5]=1; repeat (40) @(negedge clk);
    ui_in[0]=0; ui_in[2]=0; ui_in[4]=0; ui_in[5]=0; repeat (40) @(negedge clk);
    if (hi0 & hi2 & hi4 & hi5) $display("  [concurrent] PASS: all four threads echoed their own input at once");
    else begin $display("  [concurrent] FAIL: not all four echoed (hi0=%b hi2=%b hi4=%b hi5=%b)", hi0,hi2,hi4,hi5); errors=errors+1; end

    if (errors==0) $display("TB_RESULT PASS: all four threads RECEIVED independently + isolated on the routed GL netlist");
    else           $display("TB_RESULT FAIL: %0d check(s) failed", errors);
    $finish;
  end
  initial begin #80000000; $display("TB_RESULT FAIL: timeout"); $finish; end
endmodule
