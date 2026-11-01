// pe_soc_e19_tb.v -- E19 metastability / input-jitter robustness. The A6 two-flop
// synchronizer resolves a metastable input in 0 or 1 EXTRA cycles of latency; a
// robust recogniser must tolerate that. We run the A3 UART-RX recogniser (sample at
// bit centres) with the input frame shifted by a range of jitter offsets (0..J
// cycles) relative to the time base, and require the byte to decode correctly for
// EVERY offset -- i.e. a 1-cycle (and more) synchronizer-latency uncertainty never
// changes the result.
//   iverilog -g2012 -DSIM rtl/pe_soc_e19_tb.v src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v
`timescale 1ns/1ps
module e19_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, errors = 0, k, jit, passes = 0;

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  localparam [31:0] TSTAMP6 = 32'h70200040;   // TSTAMP pin6 falling
  localparam [31:0] SAMPLE6 = 32'h70100040;   // SAMPLE mask 0x40
  reg [31:0] prog [0:18];
  initial begin
    prog[0]  = TSTAMP6;
    prog[1]  = 32'h0000006E;  // LOAD 110
    prog[2]  = SAMPLE6;
    for (k = 0; k < 7; k = k + 1) begin prog[3+2*k] = 32'h00000028; prog[4+2*k] = SAMPLE6; end
    prog[17] = 32'h30000001;  // SETC c0,1
    prog[18] = 32'h40000011;  // BRNZ ->17 spin
  end

  localparam [7:0] BYTE = 8'hB4;
  localparam P = 40, START = 50;
  integer jitter;               // extra cycles of input latency injected this run
  // drive pin6 from the time base, shifted by `jitter` cycles (the synchronizer
  // latency uncertainty). The recogniser samples at fixed centres; a correct
  // design tolerates the shift because of the 2-cycle sync + centre-sampling margin.
  always @(posedge clk) if (dut.started) begin
    if (dut.tb < START + jitter)                         ui_in[6] <= 1'b1;
    else if (dut.tb < START + jitter + P)                ui_in[6] <= 1'b0;
    else if (dut.tb < START + jitter + P + 8*P)
      ui_in[6] <= BYTE[(dut.tb - START - jitter - P) / P];
    else                                                 ui_in[6] <= 1'b1;
  end

  reg [7:0] rx;

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  task do_run; begin
    rst_n = 0; ui_in = 8'b0; ui_in[2] = 1; ui_in[6] = 1; rx = 0;
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < 19; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);
    ui_in[3] = 1; repeat (600) @(negedge clk);
    // reconstruct the byte from the 8 SAMPLE captures (rx_mem[1..8], bit pin6)
    rx = 8'b0;
    for (k = 0; k < 8; k = k + 1) rx[k] = dut.rx_mem[1 + k][6];
  end endtask

  initial begin
    // sweep jitter 0..4 cycles of injected synchronizer-latency uncertainty
    for (jit = 0; jit <= 4; jit = jit + 1) begin
      jitter = jit;
      do_run;
      if (rx === BYTE) passes = passes + 1;
      else begin errors = errors + 1; $display("  E19 FAIL jitter=%0d cycles -> rx=0x%02X (expected 0x%02X)", jit, rx, BYTE); end
    end
    if (errors == 0)
      $display("TB_RESULT PASS: E19 metastability -- UART-RX recovers 0x%02X under all injected sync-latency offsets (0..4 cycles), %0d/5 runs", BYTE, passes);
    else
      $display("TB_RESULT FAIL: errors=%0d (%0d/5 passed)", errors, passes);
    $finish;
  end
endmodule
