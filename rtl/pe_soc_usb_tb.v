// pe_soc_usb_tb.v -- low-speed USB on the REAL hardened SoC RTL.
//
// ONE firmware (test/usb_rtl/gen.ml) runs on the real integrated chip and drives a
// low-speed USB differential pair: D+ = uo_out[0], D- = uo_out[1] (complement),
// NRZI-encoded + bit-stuffed + CRC'd by the host and emitted on the bit-period grid.
//
// This testbench is the HOST MODEL ON THE PINS. It loads the firmware over the SPI
// host port, runs the chip, and then -- exactly as a USB host reads the line --
// samples uo_out[0]/[1] at every bit centre:
//   * it waits for the first rising edge on D+ (SYNC always begins with a K symbol,
//     D+ high), which marks the start of symbol 0 (the line idles J = D+ low);
//   * from there it samples at symbol-centre = t0 + k*P + P/2 clocks, for all NSAMP
//     symbols, 1 tick = 1 clock @ the 50 MHz sim clock;
//   * at each centre it checks D- == ~D+ (a valid J/K differential), and records D+.
// It then compares the recovered D+ level stream to EXP (the emitted NRZI stream,
// $readmemh'd from gen.ml's .exp) and asserts recovered == EXP.
//
//   iverilog -g2012 -DSIM rtl/pe_soc_usb_tb.v \
//     src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_sram.v rtl/sram_behav_sim.v
//   vvp a.out +PROG=<hex> +NWORDS=<n> +NSAMP=<n> +EXP=<expfile> +NEXP=<w> +P=<ticks>
`timescale 1ns/1ps
module usb_tb;
  reg clk = 0, rst_n = 0;
  reg  [7:0] ui_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  wire [7:0] uio_in = 8'b0;          // USB is emit-only here: host reads uo_out pins

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));

  always #10 clk = ~clk;   // 50 MHz

  reg [1023:0] progfile, expfile;
  integer NWORDS, NSAMP, NEXP, P;
  reg [31:0] prog [0:511];
  reg [31:0] expw [0:63];
  reg [31:0] rec  [0:63];            // recovered D+ bits, 32 per word, sample order
  integer wi, bi, k, errors, diff_errs;
  reg dpv, dmv;
  reg [31:0] gotw, wantw, mask;

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  initial begin
    errors = 0; diff_errs = 0;
    if (!$value$plusargs("NWORDS=%d", NWORDS)) NWORDS = 0;
    if (!$value$plusargs("NSAMP=%d",  NSAMP))  NSAMP  = 0;
    if (!$value$plusargs("NEXP=%d",   NEXP))   NEXP   = 0;
    if (!$value$plusargs("P=%d",      P))      P      = 33;
    if (!$value$plusargs("PROG=%s",   progfile)) begin
      $display("TB_RESULT FAIL: no +PROG=<hex> given"); $finish; end
    if (!$value$plusargs("EXP=%s",    expfile)) begin
      $display("TB_RESULT FAIL: no +EXP=<file> given"); $finish; end
    for (k = 0; k < 512; k = k + 1) prog[k] = 32'h0;
    for (k = 0; k < 64;  k = k + 1) begin expw[k] = 32'h0; rec[k] = 32'h0; end
    $readmemh(progfile, prog);
    $readmemh(expfile,  expw);

    // ---- reset, then load the firmware over the SPI host port (run=0) ----
    ui_in = 8'b0; ui_in[2] = 1; rst_n = 0;      // cs high, load mode
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;   // cs low: start loading
    for (wi = 0; wi < NWORDS; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);

    // ---- run: the chip drives D+/D- with the NRZI-encoded packet ----
    ui_in[3] = 1;                                // run mode

    // host: wait for the first rising edge on D+ (start of SYNC's first K symbol)
    @(posedge uo_out[0]);
    @(negedge clk);                              // align to a clean clock phase

    // sample at each symbol centre: symbol 0 centre is +P/2 from here, then +P each
    repeat (P/2) @(negedge clk);
    for (k = 0; k < NSAMP; k = k + 1) begin
      dpv = uo_out[0];                           // D+
      dmv = uo_out[1];                           // D-
      if (dmv !== ~dpv) diff_errs = diff_errs + 1; // must be a valid J/K pair
      if (dpv) rec[k/32][k%32] = 1'b1;
      if (k != NSAMP-1) repeat (P) @(negedge clk);
    end
    ui_in[3] = 0;

    // ---- compare recovered D+ stream to EXP, word by word ----
    for (wi = 0; wi < NEXP; wi = wi + 1) begin
      gotw  = rec[wi];
      wantw = expw[wi];
      if (wi == NEXP-1 && (NSAMP % 32) != 0)
        mask = (32'b1 << (NSAMP % 32)) - 32'b1;
      else
        mask = 32'hFFFF_FFFF;
      if ((gotw & mask) !== (wantw & mask)) begin
        errors = errors + 1;
        $display("  word %0d: recovered=0x%08X expected=0x%08X (mask=0x%08X)",
                 wi, gotw, wantw, mask);
      end
    end

    if (errors == 0 && diff_errs == 0)
      $display("TB_RESULT PASS: USB packet recovered on real RTL == emitted (%0d symbols, D-=~D+ ok)",
               NSAMP);
    else
      $display("TB_RESULT FAIL: %0d word mismatch(es), %0d differential error(s) over %0d symbols",
               errors, diff_errs, NSAMP);
    $finish;
  end

  // watchdog
  initial begin #20000000; $display("TB_RESULT FAIL: timeout"); $finish; end
endmodule
