// pe_top_tb.v -- end-to-end functional sim of the integrated core: run a UART
// program from a ROM through pe_top and check the emitted pin0 waveform decodes
// to the intended byte. Proves the hardened datapath (sequencer + PIFO + time
// base + pin driver + priming) actually works, not just that it synthesises.
`timescale 1ns/1ps
module pe_top_tb;
  reg clock = 0, clear = 1;
  reg [31:0] instr;
  wire [15:0] pins;
  wire [8:0] pc;
  reg [7:0] rx; integer k;

  pe_top dut (.clock(clock), .clear(clear), .instr(instr), .pc(pc), .pins(pins));

  // UART 0x55, appointment style (bit period 434)
  reg [31:0] rom [0:5];
  initial begin
    rom[0] = 32'h00000055; // LOAD 0x55
    rom[1] = 32'h30000007; // SETC c0, 7
    rom[2] = 32'h100001B2; // SET  p0, 0 [434]  (start)
    rom[3] = 32'h200001B2; // SHIFT p0   [434]  (data, loops)
    rom[4] = 32'h40000003; // BRNZ c0, ->3
    rom[5] = 32'h100101B2; // SET  p0, 1 [434]  (stop)
  end

  always #10 clock = ~clock;                 // 50 MHz
  always @(*) instr = (pc < 6) ? rom[pc] : 32'd0;

  // sample pin0 at bit centres in time-base cycles, LSB-first
  always @(posedge clock)
    if (dut.started)
      for (k = 0; k < 8; k = k + 1)
        if (dut.tb == (434*(k+1) + 217)) rx[k] <= pins[0];

  initial begin
    rx = 8'b0;
    #40 clear = 0;
    #120000;
    if (rx === 8'h55) $display("TB_RESULT PASS: integrated core emitted UART 0x%02h (want 0x55)", rx);
    else              $display("TB_RESULT FAIL: got 0x%02h", rx);
    $finish;
  end
endmodule
