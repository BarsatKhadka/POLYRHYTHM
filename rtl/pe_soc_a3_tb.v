// pe_soc_a3_tb.v -- A3 input appointments on the real integrated SoC. A UART-RX
// recogniser program (TSTAMP the start edge, then SAMPLE the 8 bit-centres) runs
// against a live UART frame driven on input pin6 (ui_in[6]); the captured bits are
// checked to reassemble the byte, the start-edge timestamp is checked, and the
// A4 parallel read-back port (ui_in[4]=read-enable, ui_in[5]=advance) is exercised.
//   iverilog -g2012 -DSIM rtl/pe_soc_a3_tb.v src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_flop.v
`timescale 1ns/1ps
module a3_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, errors = 0, k;

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  // Recogniser program (pin6 = UART RX line, mask 0x40):
  //  TSTAMP pin6 falling      -> rx[0] = (tag 10, start-edge time)
  //  LOAD 110 ; SAMPLE 0x40   -> rx[1] = bit0  (fires at tb=110)
  //  (LOAD 40 ; SAMPLE 0x40) x7 -> rx[2..8] = bits 1..7 (tb 150,190,...,390)
  // encodings: SETM family op=7 (0x7.......). kind in flags[5:4]: SAMPLE=01 (0x10<<16
  //   -> flags byte 0x10 => word bit 20). TSTAMP=10 (flags 0x20), edge rising=bit0.
  //  TSTAMP pin6 falling: op7, kind=10 (flags[5:4]=10 -> flags=0x20), edge=0, operand=1<<6=0x40
  //     word = 0x7000_0000 | (0x20<<16) | 0x40 = 0x70200040
  //  SAMPLE mask 0x40: op7, kind=01 (flags=0x10), operand=0x40 -> 0x70100040
  //  LOAD n: 0x0000_00nn
  localparam [31:0] TSTAMP6 = 32'h70200040;
  localparam [31:0] SAMPLE6 = 32'h70100040;
  // ends with a 2-instruction spin (SETC c0,1 ; BRNZ c0,->17) so pc never runs off
  // into uninitialised memory (which would decode as spurious ops and re-arm TSTAMP).
  reg [31:0] prog [0:18];
  initial begin
    prog[0]  = TSTAMP6;
    prog[1]  = 32'h0000006E;  // LOAD 110
    prog[2]  = SAMPLE6;
    for (k = 0; k < 7; k = k + 1) begin
      prog[3 + 2*k] = 32'h00000028; // LOAD 40
      prog[4 + 2*k] = SAMPLE6;
    end
    prog[17] = 32'h30000001;  // SETC c0, 1   (addr 17 = loop top)
    prog[18] = 32'h40000011;  // BRNZ c0, ->17 (spin forever)
  end

  // UART frame on pin6, timed against the internal time base dut.tb.
  // byte 0x53 = 0b01010011, LSB-first. P=40 ticks/bit, start falls at tb=50.
  localparam [7:0] BYTE = 8'h53;
  localparam P = 40, START = 50;
  always @(posedge clk) begin
    if (dut.started) begin
      if (dut.tb < START)                       ui_in[6] <= 1'b1;             // idle
      else if (dut.tb < START + P)              ui_in[6] <= 1'b0;             // start bit
      else if (dut.tb < START + P + 8*P) begin                               // 8 data bits
        ui_in[6] <= BYTE[(dut.tb - START - P) / P];
      end else                                  ui_in[6] <= 1'b1;             // stop/idle
    end
  end

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  reg [7:0] recovered;
  integer start_ts;
  initial begin
    ui_in = 8'b0; ui_in[2] = 1; ui_in[6] = 1; rst_n = 0;
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < 19; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);
    ui_in[3] = 1;                       // run
    repeat (600) @(negedge clk);        // run past the whole frame (tb ~ 390)

    // --- check captures via the RX FIFO (hierarchical) ---
    // Expect 9 entries: rx[0]=start timestamp (tag 10), rx[1..8]=bit samples (tag 01).
    if (dut.rx_wr !== 5'd9) begin
      errors = errors + 1; $display("  FAIL capture count: rx_wr=%0d (expected 9)", dut.rx_wr);
    end
    if (dut.rx_mem[0][17:16] !== 2'b10) begin
      errors = errors + 1; $display("  FAIL rx[0] tag=%b (expected 10 TSTAMP)", dut.rx_mem[0][17:16]);
    end
    start_ts = dut.rx_mem[0][15:0];
    // start edge is at tb=50, +2 sync +~1 detect -> expect ~52..54
    if (start_ts < 50 || start_ts > 56) begin
      errors = errors + 1; $display("  FAIL start timestamp=%0d (expected ~52)", start_ts);
    end
    recovered = 8'b0;
    for (k = 0; k < 8; k = k + 1) begin
      if (dut.rx_mem[1 + k][17:16] !== 2'b01) begin
        errors = errors + 1; $display("  FAIL rx[%0d] tag not SAMPLE", 1 + k);
      end
      recovered[k] = dut.rx_mem[1 + k][6];   // sampled pin6 bit
    end
    if (recovered !== BYTE) begin
      errors = errors + 1; $display("  FAIL recovered byte 0x%02X (expected 0x%02X)", recovered, BYTE);
    end

    // --- exercise the A4 parallel read-back port: read rx[0] out on the pins ---
    ui_in[3] = 1; ui_in[4] = 1; repeat (4) @(negedge clk);       // read-enable (allow sync)
    if ({uio_out, uo_out} !== dut.rx_mem[0][15:0]) begin
      errors = errors + 1;
      $display("  FAIL readback head = %h (expected %h)", {uio_out, uo_out}, dut.rx_mem[0][15:0]);
    end
    ui_in[5] = 1; repeat (4) @(negedge clk); ui_in[5] = 0;       // advance (pop) -- hold through the 2-flop sync + edge detect
    repeat (4) @(negedge clk);
    if ({uio_out, uo_out} !== dut.rx_mem[1][15:0]) begin
      errors = errors + 1;
      $display("  FAIL readback after pop = %h (expected %h)", {uio_out, uo_out}, dut.rx_mem[1][15:0]);
    end

    if (errors == 0)
      $display("TB_RESULT PASS: A3 UART-RX recogniser -- byte 0x%02X recovered from 8 SAMPLE appts, start-edge TSTAMP=%0d, A4 read-back OK", recovered, start_ts);
    else
      $display("TB_RESULT FAIL: errors=%0d recovered=0x%02X", errors, recovered);
    $finish;
  end
endmodule
