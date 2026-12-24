// pe_soc_mt_hs_bigmem_dshot_tb.v -- DShot-class (pulse-WIDTH-coded) EMIT on ONE
// THREAD of the grown four-thread engine (src/pe_soc_mt_hs_bigmem.v, 50 w/thread).
//
// The 6-bit DShot firmware (test/dshot_loopback6/*.hex, 50 words -- only fits because
// of the 32->50 growth) is loaded into THREAD 0 and run. It emits, per bit, a high
// pulse whose WIDTH encodes the bit (short=20 / long=40 ticks) on uo_out[0]. The
// firmware WAITPINs on the looped-back line, so this TB wires uo_out[0]->uio_in[0]
// (pin8) to pace it. The TB (scope) measures each high-pulse width on uo_out[0],
// thresholds at 30, reconstructs LSB-first, and asserts recovered == payload.
//
// Honest scope: mt_hs has no on-chip TSTAMP/RX-FIFO readback (single-thread feature),
// so recovery is TB-side width measurement -- thread0 EMISSION of the DShot waveform.
//
//   iverilog -g2012 -DSIM rtl/pe_soc_mt_hs_bigmem_dshot_tb.v \
//     src/pe_soc_mt_hs_bigmem.v src/sequencer.v src/prog_mem_flop.v \
//     eval/headsort/pifo_headsort.v
//   vvp a.out +PROG=<hex> +NWORDS=n +NBITS=7 +THR=30 +EXP=hex
`timescale 1ns/1ps
module mt_hs_bigmem_dshot_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  wire [7:0] uio_in = {7'b0, uo_out[0]};     // loopback wire -> pin8

  tt_um_barsat_pe_chip_mt_hs_bigmem dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  reg [1023:0] progfile;
  integer NWORDS, NBITS, THR;
  reg [31:0] EXP;
  reg [31:0] prog [0:63];
  integer wi, bi, k;

  // measure high-pulse widths on uo_out[0] in dut.tb units
  reg prev = 0;
  integer rise_tb, bitn;
  reg [31:0] recovered;
  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  always @(posedge clk) if (dut.started) begin
    if (uo_out[0] && !prev) rise_tb = dut.tb;            // rising edge
    if (!uo_out[0] && prev) begin                        // falling edge -> width
      if (bitn < NBITS) begin
        if ((dut.tb - rise_tb) >= THR) recovered[bitn] = 1'b1;
        bitn = bitn + 1;
      end
    end
    prev = uo_out[0];
  end

  integer errors = 0;
  initial begin
    if (!$value$plusargs("NWORDS=%d", NWORDS)) NWORDS = 0;
    if (!$value$plusargs("NBITS=%d",  NBITS))  NBITS  = 7;
    if (!$value$plusargs("THR=%d",    THR))    THR    = 30;
    if (!$value$plusargs("EXP=%h",    EXP))    EXP    = 32'hDEAD;
    if (!$value$plusargs("PROG=%s",   progfile)) begin
      $display("TB_RESULT FAIL: no +PROG"); $finish; end
    for (k = 0; k < 64; k = k + 1) prog[k] = 32'h0;
    recovered = 32'b0; bitn = 0; rise_tb = 0;
    $readmemh(progfile, prog);

    ui_in = 8'b0; ui_in[2] = 1; rst_n = 0;
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < NWORDS; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);
    ui_in[3] = 1;
    repeat (6000) @(negedge clk);

    if (bitn < NBITS) begin errors = errors + 1;
      $display("TB_RESULT FAIL: only %0d/%0d bit-pulses seen", bitn, NBITS); end
    else if ((recovered & ((32'b1<<NBITS)-1)) !== (EXP & ((32'b1<<NBITS)-1))) begin
      errors = errors + 1;
      $display("TB_RESULT FAIL: recovered=0x%02X expected=0x%02X (nbits=%0d)",
               recovered, EXP, NBITS); end
    else
      $display("TB_RESULT PASS: thread0 emitted DShot-%0d, scope-recovered=0x%02X == payload",
               NBITS, recovered);
    $finish;
  end
  initial begin #8000000; $display("TB_RESULT FAIL: timeout"); $finish; end
endmodule
