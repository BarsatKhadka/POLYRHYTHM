// pe_soc_eth10baset_loopback_tb.v -- 10BASE-T Manchester line-timing emit +
// RX CLOCK-RECOVERY recognise, over a physically looped-back pin, on the real
// integrated SoC (src/pe_soc.v + deps). At the TRUE 10BASE-T half-bit: run this
// TB with +HALFP_PS=8333 for a 60 MHz clock (16.667 ns period) so 3 ticks/half-bit
// == 50 ns, the real 10BASE-T Manchester half-bit (enabler A). Default 50 MHz.
//
// ONE firmware (test/eth_10baset_rtl/gen.ml) EMITS a Manchester-encoded frame on
// uo_out[0] and, in the SAME run, TIMESTAMPS each looped-back edge (uio_in[0],
// seq pin 8) with the A3 TSTAMP unit, gated by WAITPIN (single-armed-unit
// serialisation). The TB wires uo_out[0] -> uio_in[0], reads the NEDGES 16-bit
// timestamps back over the A4 parallel port (black box; identical TB on RTL and
// netlist), then performs GENUINE RX CLOCK RECOVERY: T = min inter-edge interval,
// quantise each interval to 1T/2T, rebuild the half-bit grid from the known idle
// level, decode bit j = level of its 2nd half-bit. Asserts recovered == emitted.
//
//   iverilog -g2012 -DSIM -o /tmp/eth.vvp rtl/pe_soc_eth10baset_loopback_tb.v \
//        src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v
//   vvp /tmp/eth.vvp +PROG=f.hex +NWORDS=n +NBITS=6 +NEDGES=e +IDLE=i +EXP=v +HALFP_PS=8333
`timescale 1ns/1ps
module eth10_loopback_tb;
  reg clk = 0, rst_n = 0;
  reg  [7:0] ui_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;

  // THE LOOPBACK WIRE: chip output pin uo_out[0] -> chip input pin uio_in[0]
  wire [7:0] uio_in = {7'b0, uo_out[0]};

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));

  // configurable clock: +HALFP_PS (ps). 10000 = 50 MHz, 8333 = 60 MHz.
  real    halfp_ns;
  integer halfp_ps;
  initial begin
    if (!$value$plusargs("HALFP_PS=%d", halfp_ps)) halfp_ps = 10000;
    halfp_ns = halfp_ps / 1000.0;
    forever #(halfp_ns) clk = ~clk;
  end

  reg [1023:0] progfile;
  integer NWORDS, NBITS, NEDGES, IDLE, EXP;
  reg [31:0] prog [0:63];
  reg [15:0] ts [0:31];
  integer wi, bi, k, i, u, recov, errors;
  integer d [0:31];
  integer pos [0:31];
  integer hh [0:31];
  integer T, kstart, kend, la;

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  initial begin
    errors = 0; recov = 0;
    if (!$value$plusargs("NWORDS=%d", NWORDS)) NWORDS = 0;
    if (!$value$plusargs("NBITS=%d",  NBITS))  NBITS  = 6;
    if (!$value$plusargs("NEDGES=%d", NEDGES)) NEDGES = 0;
    if (!$value$plusargs("IDLE=%d",   IDLE))   IDLE   = 0;
    if (!$value$plusargs("EXP=%d",    EXP))    EXP    = 0;
    if (!$value$plusargs("PROG=%s",   progfile)) begin
      $display("TB_RESULT FAIL: no +PROG=<hex> given"); $finish;
    end
    for (k = 0; k < 64; k = k + 1) prog[k] = 32'h0;
    $readmemh(progfile, prog);

    // reset, load firmware over SPI host port (run=0)
    ui_in = 8'b0; ui_in[2] = 1; rst_n = 0;
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < NWORDS; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);

    // run: emit the Manchester frame, loop back, TSTAMP every edge
    ui_in[3] = 1;
    repeat (4000) @(negedge clk);

    // read NEDGES 16-bit timestamps back over the A4 parallel port
    ui_in[7] = 1'b0;
    for (k = 0; k < NEDGES; k = k + 1) begin
      ui_in[4] = 1; repeat (4) @(negedge clk);
      ts[k] = {uio_out, uo_out};
      ui_in[5] = 1; repeat (4) @(negedge clk);
      ui_in[5] = 0; repeat (2) @(negedge clk);
    end
    ui_in[4] = 0;

    // ---- GENUINE RX CLOCK RECOVERY from the edge timestamps ----
    if (NEDGES < 2) begin
      $display("TB_RESULT FAIL: too few timestamps (%0d)", NEDGES); $finish;
    end
    if ($test$plusargs("DUMP")) begin
      $write("TS:");
      for (i = 0; i < NEDGES; i = i + 1) $write(" %0d", ts[i]);
      $write("  intervals:");
      for (i = 0; i < NEDGES-1; i = i + 1) $write(" %0d", ts[i+1]-ts[i]);
      $write("\n");
    end
    T = ts[1] - ts[0];
    for (i = 0; i < NEDGES-1; i = i + 1) begin
      d[i] = ts[i+1] - ts[i];
      if (d[i] < T) T = d[i];
    end
    if (T <= 0) begin $display("TB_RESULT FAIL: recovered T<=0"); $finish; end
    pos[0] = 0;
    for (i = 1; i < NEDGES; i = i + 1) begin
      u = (d[i-1] + T/2) / T;
      if (u < 1) u = 1;
      pos[i] = pos[i-1] + u;
    end
    for (k = 0; k < 2*NBITS; k = k + 1) hh[k] = IDLE;
    for (i = 0; i < NEDGES; i = i + 1) begin
      la = (i % 2 == 0) ? (1 - IDLE) : IDLE;
      kstart = pos[i];
      kend   = (i+1 < NEDGES) ? pos[i+1] : 2*NBITS;
      if (kend > 2*NBITS) kend = 2*NBITS;
      for (k = kstart; k < kend; k = k + 1) hh[k] = la;
    end
    recov = 0;
    for (k = 0; k < NBITS; k = k + 1)
      if (hh[2*k+1] == 1) recov = recov | (1 << k);

    if (recov !== EXP) begin
      errors = errors + 1;
      $display("TB_RESULT FAIL: recovered 0x%02x != emitted 0x%02x (NBITS=%0d NEDGES=%0d recovered_T=%0d ticks)",
               recov, EXP, NBITS, NEDGES, T);
    end else
      $display("TB_RESULT PASS: 10BASE-T Manchester recovered 0x%02x == emitted 0x%02x (clock-recovered T=%0d ticks, %0d edges)",
               recov, EXP, T, NEDGES);
    $finish;
  end

  initial begin #8000000; $display("TB_RESULT FAIL: timeout"); $finish; end
endmodule
