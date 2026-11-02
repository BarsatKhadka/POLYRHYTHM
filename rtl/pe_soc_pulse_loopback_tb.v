// pe_soc_pulse_loopback_tb.v -- B2 WHOLE-CHIP PULSE-TIMING loopback: emit + recognise
// a servo-PWM pulse over a physically looped-back pin, on the real integrated SoC
// (src/pe_soc.v + deps), and (unchanged) on the yosys GATE NETLIST.
//
// ONE firmware runs on the chip. It EMITS a high pulse on output pin uo_out[0] and,
// in the SAME run, RECOGNISES it from the looped-back input pin uio_in[0] (sequencer
// pin 8) with two A3 TSTAMP edge-timestamp appointments -- rising then falling --
// gated by WAITPIN so the single edge-capture unit catches the rising edge, disarms,
// and is re-armed for the falling edge. The recovered pulse WIDTH = t_fall - t_rise.
//
// This testbench PHYSICALLY WIRES uo_out[0] -> uio_in[0] (the loopback wire) and reads
// the two 16-bit timestamps back out over the A4 parallel port (ui_in[4]=read-enable,
// ui_in[5]=advance) -- a BLACK-BOX read over the real pins, so this identical TB runs
// on the RTL and on the flattened gate netlist with no hierarchical probes.
//
// The firmware .hex and the emitted servo position W (in scaled ticks) come from the
// generator test/pulse_loopback/gen.ml (built from the frozen ISA + emulator-self-
// checked under the same loopback: the model recovers W exactly). Both edges traverse
// the SAME output->loop->2-flop-sync->edge-detector path, so the constant pipeline
// latency cancels in the difference; the RTL edge detector leaves a single constant
// tick (+PIPE, default 1) between the two edges. The TB asserts
//   (recovered_width - PIPE) == W
// for each position, i.e. the recovered servo position equals the emitted one.
//
//   RTL:     iverilog -g2012 -DSIM rtl/pe_soc_pulse_loopback_tb.v \
//              src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v
//   Driven by plusargs: +PROG=<hex> +NWORDS=<n> +W=<emitted ticks> [+PIPE=<n>]
`timescale 1ns/1ps
module pulse_loopback_tb;
  reg clk = 0, rst_n = 0;
  reg  [7:0] ui_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;

  // ---- THE LOOPBACK WIRE: chip output pin uo_out[0] -> chip input pin uio_in[0] ----
  wire [7:0] uio_in = {7'b0, uo_out[0]};

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));

  always #10 clk = ~clk;   // 50 MHz

  // ---- plusargs ----
  reg [1023:0] progfile;
  integer NWORDS, W, PIPE;
  reg [31:0] prog [0:63];
  reg [15:0] ts [0:1];       // the two recovered timestamps
  integer wi, bi, k, width, errors;

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  initial begin
    errors = 0;
    if (!$value$plusargs("NWORDS=%d", NWORDS)) NWORDS = 0;
    if (!$value$plusargs("W=%d",      W))      W      = 0;
    if (!$value$plusargs("PIPE=%d",   PIPE))   PIPE   = 1;
    if (!$value$plusargs("PROG=%s",   progfile)) begin
      $display("TB_RESULT FAIL: no +PROG=<hex> given"); $finish;
    end
    for (k = 0; k < 64; k = k + 1) prog[k] = 32'h0;
    $readmemh(progfile, prog);

    // ---- reset, then load the firmware over the SPI host port (run=0) ----
    ui_in = 8'b0; ui_in[2] = 1; rst_n = 0;      // cs high, load mode
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;   // cs low: start loading
    for (wi = 0; wi < NWORDS; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);

    // ---- run: emit the pulse on uo_out[0], loop back to uio_in[0], TSTAMP both edges ----
    ui_in[3] = 1;                                // run mode
    repeat (1200) @(negedge clk);                // past the whole pulse + both captures

    // ---- read the two 16-bit timestamps back out over the A4 parallel port (black box) ----
    ui_in[7] = 1'b0;                             // select RX head data word (not status)
    for (k = 0; k < 2; k = k + 1) begin
      ui_in[4] = 1; repeat (4) @(negedge clk);   // read-enable; allow 2-flop sync
      ts[k] = {uio_out, uo_out};                 // {uio_out,uo_out} == rx_head[15:0] (timestamp)
      ui_in[5] = 1; repeat (4) @(negedge clk);   // advance (pop) -- hold through sync
      ui_in[5] = 0; repeat (2) @(negedge clk);
    end
    ui_in[4] = 0;

    width = ts[1] - ts[0];
    if ((width - PIPE) !== W) begin
      errors = errors + 1;
      $display("TB_RESULT FAIL: t_rise=%0d t_fall=%0d width=%0d -> position=%0d expected W=%0d",
               ts[0], ts[1], width, width - PIPE, W);
    end else
      $display("TB_RESULT PASS: servo pulse t_rise=%0d t_fall=%0d width=%0d ticks -> position=%0d == emitted W=%0d (TSTAMP edge-diff; +PIPE=%0d const)",
               ts[0], ts[1], width, width - PIPE, W, PIPE);
    $finish;
  end

  // watchdog
  initial begin #2000000; $display("TB_RESULT FAIL: timeout"); $finish; end
endmodule
