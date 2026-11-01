// pe_uart_gl_tb.v -- E21 UART-RX on the GATE netlist, checked through PINS only.
// The A3 UART-RX TBs in rtl/ probe the capture FIFO array (dut.rx_mem[i]) directly;
// that array does not survive synthesis as an indexable memory (it becomes per-entry
// escaped nets), so it cannot be read on a flattened gate netlist. This variant runs
// the identical A3 recogniser program and UART frame, then recovers the byte the way
// a real chip test would: it pops the 9 capture entries out through the A4 parallel
// read-back port ({uio_out,uo_out} = entry[15:0]; ui_in[4]=read-enable, ui_in[5]=advance)
// and reassembles the byte from bit6 of the 8 SAMPLE entries. No internal probe, so it
// runs on RTL and on the SDF-annotated gate netlist alike (+define GLSDF adds SDF).
`timescale 1ns/1ps
module pe_uart_gl_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, k, errors = 0;

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
`ifdef GLSDF
  reg [1023:0] _sdf;
  initial if ($value$plusargs("sdf=%s", _sdf)) $sdf_annotate(_sdf, dut);
`endif
  always #10 clk = ~clk;

  localparam [31:0] TSTAMP6 = 32'h70200040;
  localparam [31:0] SAMPLE6 = 32'h70100040;
  reg [31:0] prog [0:18];
  initial begin
    prog[0]  = TSTAMP6;
    prog[1]  = 32'h0000006E;
    prog[2]  = SAMPLE6;
    for (k = 0; k < 7; k = k + 1) begin
      prog[3 + 2*k] = 32'h00000028;
      prog[4 + 2*k] = SAMPLE6;
    end
    prog[17] = 32'h30000001;
    prog[18] = 32'h40000011;
  end

  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  // started flag mirrored from the pins: the chip starts driving when running.
  // We instead gate the UART frame on an internal-independent counter: hold idle
  // until the program is loaded and run asserted, then time from run.
  localparam [7:0] BYTE = 8'h53;
  localparam P = 40, START = 50;
  reg running = 0; integer tb = 0;
  always @(posedge clk) if (running) tb <= tb + 1;
  always @(posedge clk) begin
    if (running) begin
      if (tb < START)                ui_in[6] <= 1'b1;
      else if (tb < START + P)       ui_in[6] <= 1'b0;
      else if (tb < START + P + 8*P) ui_in[6] <= BYTE[(tb - START - P)/P];
      else                           ui_in[6] <= 1'b1;
    end
  end

  reg [7:0] rb [0:8];     // recovered low-byte of each popped entry
  reg [7:0] recovered;
  initial begin
    ui_in = 8'b0; ui_in[2] = 1; ui_in[6] = 1; rst_n = 0;
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < 19; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_in[2] = 1; repeat (4) @(negedge clk);
    ui_in[3] = 1; running <= 1;           // run + start the frame clock
    repeat (600) @(negedge clk);          // let the 9 captures complete

    // pop all 9 entries out through the A4 read-back port
    ui_in[4] = 1; repeat (4) @(negedge clk);      // read-enable (allow sync)
    for (k = 0; k < 9; k = k + 1) begin
      rb[k] = uo_out;                              // entry[7:0] -> uo_out (bit6 = sampled pin6)
      ui_in[5] = 1; repeat (4) @(negedge clk); ui_in[5] = 0; repeat (4) @(negedge clk);
    end
    // entry0 = start-edge TSTAMP (discard); entries 1..8 = the 8 bit SAMPLEs
    recovered = 8'b0;
    for (k = 0; k < 8; k = k + 1) recovered[k] = rb[1 + k][6];
    if (recovered !== BYTE) errors = errors + 1;
    if (errors == 0)
      $display("TB_RESULT PASS: UART-RX (A4 pin read-back) recovered byte 0x%02X", recovered);
    else
      $display("TB_RESULT FAIL: UART-RX recovered 0x%02X (expected 0x%02X)", recovered, BYTE);
    $finish;
  end
endmodule
