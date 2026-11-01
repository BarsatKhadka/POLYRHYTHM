// pe_soc_bridge_tb.v -- B8/A10 RXLD on the real SoC. Firmware releases the uio bus,
// SAMPLEs the byte present on it into the RX FIFO, then RXLD pops that capture back
// into the accumulator (the receive->datapath feedback loop). We check dut.shifter
// holds the received value -- proving a received byte can re-enter the datapath to be
// retransmitted (bridge, B8) or branched on (A10).
//   iverilog -g2012 -DSIM rtl/pe_soc_bridge_tb.v src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v
`timescale 1ns/1ps
module bridge_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi;

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  // SETM HIZ 0xFF00 (release uio) ; LOAD 5 ; SAMPLE 0xFF00 (capture uio_in at tb=5) ;
  // SETC c0,20 ; BRNZ c0,->4 (burn cycles so tb passes 5 and the capture lands) ;
  // RXLD (acc <- RX head = {uio_in,0} = 0x5A00) ; spin.
  reg [31:0] prog [0:7];
  initial begin
    prog[0] = 32'h7002FF00;   // SETM OUTPUT HIZ, mask 0xFF00 -> release pins 8-15
    prog[1] = 32'h00000005;   // LOAD 5   (SAMPLE delay)
    prog[2] = 32'h7010FF00;   // SAMPLE mask 0xFF00 (kind=01)
    prog[3] = 32'h30000014;   // SETC c0, 20
    prog[4] = 32'h40000004;   // BRNZ c0, ->4  (burn ~40 cycles)
    prog[5] = 32'h70300000;   // RXLD (kind=11)
    prog[6] = 32'h30000001;   // SETC c0, 1
    prog[7] = 32'h40000006;   // BRNZ c0, ->6  (final spin)
  end

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  initial begin
    rst_n = 0; ui_in = 8'b0; ui_in[2] = 1; uio_in = 8'h5A;   // byte present on the uio bus
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < 8; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);
    ui_in[3] = 1;                      // run
    repeat (200) @(negedge clk);       // let SAMPLE fire + the loop burn + RXLD run
    // RXLD pulled the RX head ({uio_in,8'b0} = 0x5A00) into the accumulator
    if (dut.shifter[15:0] === 16'h5A00)
      $display("TB_RESULT PASS: RXLD -- received byte 0x5A on the uio bus re-entered the datapath (acc=0x%04X); bridge/parse feedback loop closed on the real RTL", dut.shifter[15:0]);
    else
      $display("TB_RESULT FAIL: acc=0x%04X (expected 0x5A00)", dut.shifter[15:0]);
    $finish;
  end
endmodule
