// sigrok_ext_emit_bm_tb.v -- emit testbench for the BIGMEM transceiver
// (tt_um_barsat_pe_chip_mt_hs_rx_bm). Thread 0 carries a 512x32 SRAM program memory,
// so a WIDE firmware (e.g. the 213-word USB low-speed packet) fits one thread. We load
// the firmware into thread 0 and park threads 1-3 on WAITPIN (their owned pins are low),
// then run and dump the chip's emitted D+/D- (uo_out[0], uo_out[1]) to a VCD so sigrok's
// usb_packet decoder can independently decode the real emission.
//
//   iverilog -g2012 -DSIM -o bm.vvp rtl/sigrok_ext_emit_bm_tb.v \
//      src/pe_soc_mt_hs_rx_bigmem.v src/sequencer.v src/pifo_headsort_rx.v \
//      src/prog_mem_flop.v rtl/sram_behav_sim.v
//   vvp bm.vvp +PROG=<hex> +NWORDS=<n> +RUNCYC=<cycles>
`timescale 1ns/1ps
module sigrok_ext_emit_bm_tb;
  reg clk = 0, rst_n = 0;
  reg  [7:0] ui_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  wire [7:0] uio_in = 8'b0;

  wire LINE0 = uo_out[0];   // USB D+
  wire LINE1 = uo_out[1];   // USB D-
  reg  MARK  = 1'b0;

  tt_um_barsat_pe_chip_mt_hs_rx_bm dut (
      .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
      .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));

  always #10 clk = ~clk;   // 50 MHz, 20 ns/tick

  reg [1023:0] progfile;
  integer NWORDS, RUNCYC;
  reg [31:0] prog [0:511];
  reg [31:0] img  [0:639];   // linear SPI image: thread0 (0..511) + threads1-3 (512..607)
  integer wi, bi, k;

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  initial begin
    if (!$value$plusargs("NWORDS=%d", NWORDS)) NWORDS = 0;
    if (!$value$plusargs("RUNCYC=%d", RUNCYC)) RUNCYC = 12000;
    if (!$value$plusargs("PROG=%s",   progfile)) begin
      $display("EMIT_FAIL: no +PROG=<hex>"); $finish;
    end

    for (k = 0; k < 512; k = k + 1) prog[k] = 32'h0;
    $readmemh(progfile, prog);

    $dumpfile("sigrok_ext_dump.vcd");
    $dumpvars(0, LINE0, LINE1, MARK);

    // thread 0 (words 0..511): the USB firmware; threads 1-3 parked on WAITPIN of their
    // own (undriven = low) pins so the arbiter grants thread 0 full issue bandwidth.
    for (k = 0; k < 640; k = k + 1) img[k] = 32'h0;
    for (k = 0; k < NWORDS && k < 256; k = k + 1) img[k] = prog[k];
    img[256] = 32'h62010000;   // thread1: WAITPIN pin2==1  (pin2 low -> park)
    img[288] = 32'h63010000;   // thread2: WAITPIN pin3==1  (pin3 low -> park)
    img[320] = 32'h65010000;   // thread3: WAITPIN pin5==1  (pin5 low -> park)

    // reset + load all 321 words (through thread3 word0 at addr 320) over host SPI.
    // long power-on reset hold so reset propagates through the interconnect-delayed GL
    // netlist (clears X on all sequential state before load) -- matches the _rx GL TBs.
    ui_in = 8'b0; ui_in[2] = 1; rst_n = 0;
    repeat (64) @(negedge clk); rst_n = 1; repeat (32) @(negedge clk); ui_in[2] = 0;
    for (wi = 0; wi < 321; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(img[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);

    // run: the chip emits the USB packet on D+/D-
    ui_in[3] = 1;
    @(negedge clk) MARK = 1'b1;
    repeat (RUNCYC) @(negedge clk);
    $finish;
  end
endmodule
