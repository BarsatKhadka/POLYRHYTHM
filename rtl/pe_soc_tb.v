// soc_tb.v -- end-to-end functional sim of the COMPLETE chip: load a UART
// program into the SRAM over the SPI host port (load mode), then run it (run
// mode) and check the emitted pin waveform decodes to the intended byte.
`timescale 1ns/1ps
module soc_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  reg [7:0] rx; integer k;

  // ui_in[0]=host_sck, [1]=host_mosi, [2]=host_cs, [3]=run
  tt_um_barsat_pe_chip dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));

  always #10 clk = ~clk;  // 50 MHz

  // UART 0x55 program, appointment style
  reg [31:0] prog [0:5];
  initial begin
    prog[0]=32'h00000055; prog[1]=32'h30000007; prog[2]=32'h100001B2;
    prog[3]=32'h200001B2; prog[4]=32'h40000003; prog[5]=32'h100101B2;
  end

  task spi_bit(input b); begin
    ui_in[1] = b;                 // mosi
    @(negedge clk); ui_in[0]=1;   // sck rising
    repeat (3) @(negedge clk);
    ui_in[0]=0;                   // sck falling
    repeat (3) @(negedge clk);
  end endtask

  integer wi, bi;
  initial begin
    rx = 0; ui_in = 8'b0;         // run=0 (load mode), cs=1, sck=0
    ui_in[2] = 1;                 // cs high
    repeat (4) @(negedge clk); rst_n = 1;
    ui_in[2] = 0;                 // cs low: start loading
    for (wi = 0; wi < 6; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1)
        spi_bit(prog[wi][bi]);
    ui_in[2] = 1;                 // cs high: done loading
    $display("DBG mem[0..5]=%08h %08h %08h %08h %08h %08h",
      dut.sram_i.mem[0],dut.sram_i.mem[1],dut.sram_i.mem[2],
      dut.sram_i.mem[3],dut.sram_i.mem[4],dut.sram_i.mem[5]);
    repeat (4) @(negedge clk);
    ui_in[3] = 1;                 // run mode
    repeat (7000) @(negedge clk);
    if (rx === 8'h55) $display("TB_RESULT PASS: complete chip loaded + ran UART 0x%02h", rx);
    else              $display("TB_RESULT FAIL: got 0x%02h", rx);
    $finish;
  end

  integer mon = 0; reg [15:0] prev_hk = 16'hFFFF;
  always @(posedge clk)
    if (ui_in[3] && mon < 30) begin
      if (dut.fire) begin
        $display("DBG FIRE tb=%0d head_key=%0d pin=%0d val=%b", dut.tb, dut.head_key, dut.head_pin, dut.head_val);
        mon = mon + 1;
      end else if (dut.head_key !== prev_hk) begin
        $display("DBG head_key -> %0d (valid=%b) at tb=%0d", dut.head_key, dut.head_valid, dut.tb);
        prev_hk = dut.head_key; mon = mon + 1;
      end
    end

  // sample uo_out[0] at bit centres once running
  always @(posedge clk)
    if (dut.started)
      for (k = 0; k < 8; k = k + 1)
        if (dut.tb == (434*(k+1) + 217)) rx[k] <= uo_out[0];
endmodule
