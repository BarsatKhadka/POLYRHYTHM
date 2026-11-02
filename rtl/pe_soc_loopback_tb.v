// pe_soc_loopback_tb.v -- B2 WHOLE-CHIP loopback: emit + recognise over a
// physically looped-back pin, on the real integrated SoC (src/pe_soc.v + deps),
// and (unchanged) on the yosys GATE NETLIST.
//
// ONE firmware runs on the chip. It EMITS a protocol waveform on output pin
// uo_out[0] and, in the SAME run, schedules A3 SAMPLE appointments on input pin
// uio_in[0]. This testbench PHYSICALLY WIRES uo_out[0] -> uio_in[0] (the loopback
// wire: chip TX pin fed straight back into a chip RX pin). The captured bits are
// read back out over the A4 parallel port (ui_in[4]=read-enable, ui_in[5]=advance)
// -- a BLACK-BOX read over the real pins, so this identical testbench runs on the
// RTL and on the flattened gate netlist with no hierarchical probes.
//
// The firmware .hex and the expected recovered value EXP come from the generator
// test/loopback_rtl/gen.ml (built from the frozen ISA + emulator-self-checked under
// the same loopback). The TB reconstructs the recovered value LSB-in-sample-order
// and asserts recovered == EXP.
//
//   RTL:     iverilog -g2012 -DSIM rtl/pe_soc_loopback_tb.v \
//              src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v
//   NETLIST: iverilog -g2012 -DSIM -DFUNCTIONAL test/ihp_udp_prims.v \
//              <sg13g2 models> /tmp/pe_gate.v src/prog_mem_flop.v rtl/pe_soc_loopback_tb.v
//   Driven by plusargs: +PROG=<hex> +NWORDS=<n> +NSAMP=<n> +EXP=<hex value>
`timescale 1ns/1ps
module loopback_tb;
  reg clk = 0, rst_n = 0;
  reg  [7:0] ui_in = 0;          // host SPI + run + A4 read-back control
  wire [7:0] uo_out, uio_out, uio_oe;

  // ---- THE LOOPBACK WIRE: chip output pin uo_out[0] -> chip input pin uio_in[0] ----
  // uio_in[0] maps to the sequencer's synchronized pin index 8; the firmware SAMPLEs
  // mask 0x100 (pin 8). All other input bits are held at 0.
  wire [7:0] uio_in = {7'b0, uo_out[0]};

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));

  always #10 clk = ~clk;   // 50 MHz

  // ---- plusargs ----
  reg [1023:0] progfile;
  integer NWORDS, NSAMP;
  reg [31:0] EXP;
  reg [31:0] prog [0:63];
  reg [31:0] recovered;
  integer wi, bi, k, errors;
  reg [15:0] word;
  reg [31:0] mask;

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  initial begin
    errors = 0;
    if (!$value$plusargs("NWORDS=%d", NWORDS)) NWORDS = 0;
    if (!$value$plusargs("NSAMP=%d",  NSAMP))  NSAMP  = 0;
    if (!$value$plusargs("EXP=%h",    EXP))    EXP    = 32'hDEAD;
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

    // ---- run: emit on uo_out[0], loop back to uio_in[0], SAMPLE into the RX FIFO ----
    ui_in[3] = 1;                                // run mode
    repeat (1600) @(negedge clk);                // past the whole frame + samples

    // ---- read the captured bits back out over the A4 parallel port (black box) ----
    recovered = 32'b0;
    ui_in[7] = 1'b0;                             // select RX head word (not status)
    for (k = 0; k < NSAMP; k = k + 1) begin
      ui_in[4] = 1; repeat (4) @(negedge clk);   // read-enable; allow 2-flop sync
      word = {uio_out, uo_out};                  // {uio_out,uo_out} == rx_head[15:0]
      recovered[k] = word[8];                    // sampled pin 8 (uio_in[0])
      ui_in[5] = 1; repeat (4) @(negedge clk);   // advance (pop) -- hold through sync
      ui_in[5] = 0; repeat (2) @(negedge clk);
    end
    ui_in[4] = 0;

    mask = (32'b1 << NSAMP) - 32'b1;
    if ((recovered & mask) !== (EXP & mask)) begin
      errors = errors + 1;
      $display("TB_RESULT FAIL: recovered=0x%04X expected=0x%04X (nsamp=%0d)",
               recovered, EXP, NSAMP);
    end else
      $display("TB_RESULT PASS: whole-chip loopback recovered=0x%04X == emitted (nsamp=%0d)",
               recovered, NSAMP);
    $finish;
  end

  // watchdog
  initial begin #2000000; $display("TB_RESULT FAIL: timeout"); $finish; end
endmodule
