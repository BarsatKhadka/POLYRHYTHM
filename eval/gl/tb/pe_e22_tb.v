// pe_e22_tb.v -- E22 pad-delay envelope. The CMOS5L I/O pads are uncharacterized,
// so we inject a lumped input+output pad delay PAD_NS (ns, set with -DPAD_NS=<n>)
// and ask: does the UART-RX protocol still decode the byte correctly?
//
// A UART-RX recogniser (the A3 program: TSTAMP the start edge, then SAMPLE the 8
// bit-centres at the program-fixed cadence) runs on ui_in[6]. The raw UART line is
// delayed by PAD_NS before it reaches the chip input, and the chip's parallel
// read-back bus is delayed by PAD_NS on the way out -- a round-trip pad budget.
// The chip samples at program-fixed times, so a growing input pad delay slides the
// bit windows past the sample points: the decode holds until the slide exceeds the
// per-bit margin (bit = P ticks = P*clk). That margin is the pad-delay envelope.
//
// Run functional (RTL): the capture FIFO (dut.rx_mem) is probed directly. A
// CAL_NS nominal calibration offset models re-centering the sampler; the reported
// envelope is measured about that offset. Prints: "E22 PAD=<n> CAL=<c> RESULT=PASS|FAIL byte=0x..".
`timescale 1ns/1ps
`ifndef PAD_NS
 `define PAD_NS 0
`endif
`ifndef CAL_NS
 `define CAL_NS 0
`endif
module pe_e22_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_drv = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, errors = 0, k;

  // input pad delay on the UART line (bit6); other inputs undelayed (host SPI etc.)
  wire [7:0] ui_in;
  assign ui_in[5:0] = ui_drv[5:0];
  assign ui_in[7]   = ui_drv[7];
  assign #(`PAD_NS) ui_in[6] = ui_drv[6];
  // output pad delay on the read-back bus
  wire [7:0] uo_d, uio_d;
  assign #(`PAD_NS) uo_d  = uo_out;
  assign #(`PAD_NS) uio_d = uio_out;

  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  localparam [31:0] TSTAMP6 = 32'h70200040;
  localparam [31:0] SAMPLE6 = 32'h70100040;
  reg [31:0] prog [0:18];
  initial begin
    prog[0]  = TSTAMP6;
    prog[1]  = 32'h0000006E;  // LOAD 110
    prog[2]  = SAMPLE6;
    for (k = 0; k < 7; k = k + 1) begin
      prog[3 + 2*k] = 32'h00000028; // LOAD 40
      prog[4 + 2*k] = SAMPLE6;
    end
    prog[17] = 32'h30000001;  // SETC c0,1
    prog[18] = 32'h40000011;  // BRNZ c0, ->17 spin
  end

  task spi_bit(input b); begin
    ui_drv[1] = b; @(negedge clk); ui_drv[0] = 1;
    repeat (3) @(negedge clk); ui_drv[0] = 0; repeat (3) @(negedge clk);
  end endtask

  // UART frame, generated against the internal time base and shifted by the
  // nominal calibration offset CAL (in ticks) so the envelope is measured about
  // the re-centred sampler. byte 0x53, P=40 ticks/bit, start falls at tb=50.
  localparam [7:0] BYTE = 8'h53;
  localparam P = 40, START = 50;
  localparam integer CAL_TICKS = `CAL_NS/20;   // 1 tick = 20 ns
  integer t;
  always @(posedge clk) begin
    if (dut.started) begin
      // CAL advances the frame (pre-offsets the sampler) so a pad delay of ~CAL
      // re-centres the decode: effective timing error ~ (PAD - CAL).
      t = $signed(dut.tb) + CAL_TICKS;
      if (t < START)                 ui_drv[6] <= 1'b1;
      else if (t < START + P)        ui_drv[6] <= 1'b0;             // start bit
      else if (t < START + P + 8*P)  ui_drv[6] <= BYTE[(t - START - P) / P];
      else                           ui_drv[6] <= 1'b1;
    end
  end

  reg [7:0] recovered;
  initial begin
    ui_drv = 8'b0; ui_drv[2] = 1; ui_drv[6] = 1; rst_n = 0;
    repeat (4) @(negedge clk); rst_n = 1; ui_drv[2] = 0;
    for (wi = 0; wi < 19; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(prog[wi][bi]);
    ui_drv[2] = 1; repeat (4) @(negedge clk);
    ui_drv[3] = 1;                      // run
    repeat (700) @(negedge clk);
    // recover the byte from the 8 SAMPLE entries (rx_mem[1..8], bit6)
    recovered = 8'b0;
    for (k = 0; k < 8; k = k + 1) recovered[k] = dut.rx_mem[1 + k][6];
    if (dut.rx_wr !== 5'd9) errors = errors + 1;
    if (recovered !== BYTE)  errors = errors + 1;
    $display("E22 PAD=%0d CAL=%0d RESULT=%s byte=0x%02X (expected 0x%02X) rx_wr=%0d",
             `PAD_NS, `CAL_NS, (errors==0)?"PASS":"FAIL", recovered, BYTE, dut.rx_wr);
    $finish;
  end
endmodule
