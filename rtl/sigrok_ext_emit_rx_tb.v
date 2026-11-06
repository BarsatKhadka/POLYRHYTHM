// sigrok_ext_emit_tb.v -- ADDITIVE testbench (does NOT modify any existing TB).
//
// Purpose: run ONE loopback/emit firmware on the REAL integrated SoC
// (src/pe_soc_mt_hs_rx.v + sequencer + pifo_headsort_rx + prog_mem (firmware -> thread0)) and DUMP the chip's actual emitted
// pin waveform (uo_out[0], uo_out[1]) to a VCD, so a third-party decoder (sigrok)
// can independently decode the waveform the chip really drives on its pins.
//
// This is the same chip, the same SPI firmware-load path, and the same run trigger
// used by rtl/pe_soc_loopback_tb.v / pe_soc_pulse_loopback_tb.v / pe_soc_usb_tb.v.
// We additionally wire the loopback (uo_out[0]->uio_in[0]) so firmwares that use
// WAITPIN/SAMPLE/TSTAMP on the looped-back line make progress; USB (emit-only) is
// unaffected. We do NOT read back over A4 here -- we only need the emitted wave.
//
//   iverilog -g2012 -DSIM -o emit.vvp rtl/sigrok_ext_emit_tb.v \
//            src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v
//   vvp emit.vvp +PROG=<hex> +NWORDS=<n> +RUNCYC=<cycles> +VCD=<out.vcd>
`timescale 1ns/1ps
module sigrok_ext_emit_tb;
  reg clk = 0, rst_n = 0;
  reg  [7:0] ui_in = 0;
  reg        run_loop = 0;   // during run, loop uo_out[0] -> ui_in[0] (thread0's OWN watched pin)
  wire [7:0] uo_out, uio_out, uio_oe;

  // loopback: on the transceiver, thread0 watches pin0 = ui_in[0] (own(0)=0x0001), so the
  // TX->RX loopback must feed ui_in[0], not uio_in[0]/pin8. During run (sck idle, cs high)
  // ui_in[0] is free to carry the looped-back line. (uio_in loop kept harmless.)
  wire [7:0] ui_in_eff = run_loop ? {ui_in[7:1], uo_out[0]} : ui_in;
  wire [7:0] uio_in = {7'b0, uo_out[0]};

  // 1-bit named alias wires -- these are what we dump, so the VCD has clean,
  // single-bit, named channels a sigrok decoder can bind to by name.
  wire LINE0 = uo_out[0];   // primary emitted data/TX/PWM/D+ line
  wire LINE1 = uo_out[1];   // secondary line (USB D-), else chip-driven nop pin
  reg  MARK  = 1'b0;        // TB-only timing reference: pulses high when the run
                            // (ui_in[3]=1) is asserted -- a reference for the emit
                            // bit grid; NOT a chip output, never fed to the decoder
                            // as data, only used to align a reconstructed clock.

  tt_um_barsat_pe_chip_mt_hs_rx dut (
    .ui_in(ui_in_eff), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));

  always #10 clk = ~clk;   // 50 MHz, 20 ns/tick

  reg [1023:0] progfile, vcdfile;
  integer NWORDS, RUNCYC;
  reg [31:0] prog [0:511];
  reg [31:0] img  [0:127];   // 128-word SPI image: thread0 firmware + parked threads 1-3
  integer wi, bi, k;

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  initial begin
    if (!$value$plusargs("NWORDS=%d", NWORDS)) NWORDS = 0;
    if (!$value$plusargs("RUNCYC=%d", RUNCYC)) RUNCYC = 1600;
    if (!$value$plusargs("PROG=%s",   progfile)) begin
      $display("EMIT_FAIL: no +PROG=<hex>"); $finish;
    end
    if (!$value$plusargs("VCD=%s", vcdfile)) vcdfile = "emit.vcd";

    for (k = 0; k < 512; k = k + 1) prog[k] = 32'h0;
    $readmemh(progfile, prog);

    $dumpfile("sigrok_ext_dump.vcd");
    $dumpvars(0, LINE0, LINE1, MARK);

    // Build the 128-word SPI image: the protocol firmware runs on THREAD 0 (words 0..31);
    // threads 1-3 are PARKED on a WAITPIN of their own (undriven=low) pin, so the
    // WAITPIN-skip arbiter grants thread0 FULL issue bandwidth (otherwise empty siblings
    // round-robin thread0 down to 1/4 rate and tight emissions underrun).
    for (k = 0; k < 128; k = k + 1) img[k] = 32'h0;
    for (k = 0; k < NWORDS && k < 32; k = k + 1) img[k] = prog[k];
    img[32] = 32'h61010000;   // thread1: WAITPIN pin1==1 (pin1 low -> park)
    img[64] = 32'h64010000;   // thread2: WAITPIN pin4==1 (pin4 low -> park)
    img[96] = 32'h65010000;   // thread3: WAITPIN pin5==1 (pin5 low -> park)

    // reset + load all 128 words over the host SPI port (run=0)
    ui_in = 8'b0; ui_in[2] = 1; rst_n = 0;
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < 128; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(img[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);

    // run: the chip emits the protocol waveform on its pins
    run_loop = 1;              // enable the pin0 TX->RX loopback (thread0's watched pin)
    ui_in[3] = 1;
    @(negedge clk) MARK = 1'b1;   // run-start timing reference (TB-only)
    repeat (RUNCYC) @(negedge clk);
    $finish;
  end
endmodule
