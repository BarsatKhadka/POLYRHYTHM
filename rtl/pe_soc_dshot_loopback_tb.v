// pe_soc_dshot_loopback_tb.v -- B2 WHOLE-CHIP PULSE-WIDTH-CODED (DShot-class) loopback:
// emit + recognise a multi-bit DShot frame over a physically looped-back pin, on the
// real integrated SoC (src/pe_soc.v + deps), and (unchanged) on the yosys GATE NETLIST.
//
// ONE firmware runs on the chip. It EMITS a DShot-NBITS frame on output pin uo_out[0]
// (each bit = a high pulse, short=0 / long=1) and, in the SAME run, RECOGNISES it from
// the looped-back input pin uio_in[0] (sequencer pin 8) with 2*NBITS A3 TSTAMP
// edge-timestamp appointments (rising,falling per bit) gated by WAITPIN so the single
// edge-capture unit catches each edge, disarms, and is re-armed. Each recovered bit =
// (t_fall - t_rise) thresholded.
//
// This testbench PHYSICALLY WIRES uo_out[0] -> uio_in[0] and reads the 2*NBITS 16-bit
// timestamps back over the A4 parallel port (ui_in[4]=read-enable, ui_in[5]=advance) --
// a BLACK-BOX read over the real pins, so the identical TB runs on RTL and on the
// flattened gate netlist with no hierarchical probes.
//
// Both edges of every bit traverse the SAME output->loop->2-flop-sync->edge-detector
// path, so the constant pipeline latency cancels in each width; the RTL edge detector
// leaves a single constant +PIPE tick per width, which the threshold absorbs (identical
// for every bit). The TB reconstructs the value LSB-first and asserts it equals the
// emitted payload EXP.
//
//   RTL:   iverilog -g2012 -DSIM rtl/pe_soc_dshot_loopback_tb.v \
//            src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v
//   Driven by plusargs: +PROG=<hex> +NWORDS=<n> +NBITS=<n> +W0=<t> +W1=<t> +EXP=<v> [+PIPE=<n>]
`timescale 1ns/1ps
module dshot_loopback_tb;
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
  integer NWORDS, NBITS, W0, W1, EXP, PIPE, THR;
  reg [31:0] prog [0:63];
  reg [15:0] ts [0:31];      // up to 16 bits * 2 timestamps
  integer wi, bi, k, width, recov, errors;

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  initial begin
    errors = 0; recov = 0;
    if (!$value$plusargs("NWORDS=%d", NWORDS)) NWORDS = 0;
    if (!$value$plusargs("NBITS=%d",  NBITS))  NBITS  = 0;
    if (!$value$plusargs("W0=%d",     W0))     W0     = 20;
    if (!$value$plusargs("W1=%d",     W1))     W1     = 40;
    if (!$value$plusargs("EXP=%d",    EXP))    EXP    = 0;
    if (!$value$plusargs("PIPE=%d",   PIPE))   PIPE   = 1;
    THR = (W0 + W1) / 2;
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

    // ---- run: emit the DShot frame, loop back, TSTAMP every edge ----
    ui_in[3] = 1;                                // run mode
    repeat (3000) @(negedge clk);                // past the whole frame + all captures

    // ---- read 2*NBITS 16-bit timestamps back over the A4 parallel port (black box) ----
    ui_in[7] = 1'b0;                             // select RX head data word (not status)
    for (k = 0; k < 2*NBITS; k = k + 1) begin
      ui_in[4] = 1; repeat (4) @(negedge clk);   // read-enable; allow 2-flop sync
      ts[k] = {uio_out, uo_out};                 // {uio_out,uo_out} == rx_head[15:0] (timestamp)
      ui_in[5] = 1; repeat (4) @(negedge clk);   // advance (pop) -- hold through sync
      ui_in[5] = 0; repeat (2) @(negedge clk);
    end
    ui_in[4] = 0;

    // ---- reconstruct LSB-first by thresholding each bit's width ----
    for (k = 0; k < NBITS; k = k + 1) begin
      width = ts[2*k + 1] - ts[2*k];
      if ((width - PIPE) >= THR) recov = recov | (1 << k);
    end

    if (recov !== EXP) begin
      errors = errors + 1;
      $display("TB_RESULT FAIL: recovered 0x%02x != emitted 0x%02x (NBITS=%0d, THR=%0d, PIPE=%0d)",
               recov, EXP, NBITS, THR, PIPE);
    end else
      $display("TB_RESULT PASS: DShot-%0d frame recovered 0x%02x == emitted 0x%02x (per-bit TSTAMP widths, threshold %0d, +PIPE=%0d const)",
               NBITS, recov, EXP, THR, PIPE);
    $finish;
  end

  // watchdog
  initial begin #4000000; $display("TB_RESULT FAIL: timeout"); $finish; end
endmodule
