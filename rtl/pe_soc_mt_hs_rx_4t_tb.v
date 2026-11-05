// pe_soc_mt_hs_rx_4t_tb.v -- FOUR-THREAD concurrent transceiver demo on the real RTL
// (src/pe_soc_mt_hs_rx.v). ALL FOUR threads receive + react on their OWN pins AT ONCE:
// each thread t SAMPLEs an input bit on one of its owned input pins, RXLDs the captured
// word back into its accumulator, and re-emits (echoes) it on an owned OUTPUT pin.
//
//   ownership masks (own(t)):  own(0)=0x0001 pin0
//                              own(1)=0x0006 pins1-2
//                              own(2)=0x0018 pins3-4
//                              own(3)=0x00E0 pins5-7
//
//   per-thread input stimulus (held stable the whole run):
//     thread0  samples pin0 (ui_in[0]) = 1  -> echoes uo_out[0] = 1
//     thread1  samples pin1 (ui_in[1]) = 0  -> echoes uo_out[1] = 0 ; marker uo_out[2]=1
//     thread2  samples pin3 (ui_in[3]) = 1  -> echoes uo_out[3] = 1 ; marker uo_out[4]=1
//     thread3  samples pin5 (ui_in[5]) = 0  -> echoes uo_out[5] = 0 ; marker uo_out[6]=1
//   (the "marker" is an unconditional SETP high on a second owned output pin, so the two
//    threads that legitimately echo a 0 are still PROVEN to have executed, not stalled.)
//   pin7 is owned by thread3 but driven by nobody -> must stay 0 (no cross-thread leak).
//
//   Distinct echoed values (1,0,1,0) + markers prove each thread echoes ITS OWN input and
//   ONLY on its owned pins -- e.g. thread1 captures 0 even though thread0's pin0 is 1.
//
//   iverilog -g2012 -o X rtl/pe_soc_mt_hs_rx_4t_tb.v src/pe_soc_mt_hs_rx.v \
//            src/sequencer.v src/prog_mem_flop.v src/pifo_headsort_rx.v ; vvp X
`timescale 1ns/1ps
module mt_hs_rx_4t_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, j, errors = 0;
  reg running = 0;

  tt_um_barsat_pe_chip_mt_hs_rx dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  reg [31:0] img [0:127];
  task clr_img; begin for (j=0;j<128;j=j+1) img[j]=32'h0; end endtask

  // SPI bit (loader clock on ui_in[0], data on ui_in[1]); only used while running==0.
  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  task load128; begin
    running = 0;
    rst_n = 0; ui_in = 8'b0; ui_in[2] = 1;
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < 128; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(img[wi][bi]);
    ui_in = 8'b0;
    repeat (4) @(negedge clk);
    running = 1;
    @(negedge clk);
  end endtask

  // ---- per-thread input stimulus (held stable through the run) ----
  // ui_in[3] IS the run signal -> it is legitimately 1, which is exactly thread2's pin3 input.
  always @(posedge clk) if (running) begin
    ui_in[3] <= 1'b1;   // run asserted (== thread2 pin3 input = 1)
    ui_in[2] <= 1'b0;   // host_cs idle (== thread1 pin2 input, not sampled)
    ui_in[0] <= 1'b1;   // thread0 pin0 input = 1
    ui_in[1] <= 1'b0;   // thread1 pin1 input = 0
    ui_in[4] <= 1'b0;   // thread2 pin4 input (not sampled)
    ui_in[5] <= 1'b0;   // thread3 pin5 input = 0
    ui_in[6] <= 1'b0;   // thread3 pin6 input (not sampled)
    ui_in[7] <= 1'b0;   // thread3 pin7 input (not sampled)
  end

  // arbiter invariants (every cycle while running+started)
  reg inv_fail_grant = 0, inv_fail_idle = 0;
  always @(posedge clk) if (running && dut.started) begin
    if (dut.grant_ok && dut.is_waitpin[dut.cur])       inv_fail_grant <= 1'b1;
    if (!dut.grant_ok && (dut.is_waitpin !== 4'b1111)) inv_fail_idle  <= 1'b1;
  end

  // per-thread recovered-value snapshots
  reg [1:0]  tag [0:3];
  reg [15:0] val [0:3];
  reg [15:0] acc [0:3];
  reg [4:0]  wrc [0:3];

  // scope indices into a generate block must be constant -> unroll per thread
  task snap; begin
    wrc[0]=dut.rxu[0].rx_wr; tag[0]=dut.rxu[0].rx_mem[0][17:16]; val[0]=dut.rxu[0].rx_mem[0][15:0]; acc[0]=dut.shifter[0][15:0];
    wrc[1]=dut.rxu[1].rx_wr; tag[1]=dut.rxu[1].rx_mem[0][17:16]; val[1]=dut.rxu[1].rx_mem[0][15:0]; acc[1]=dut.shifter[1][15:0];
    wrc[2]=dut.rxu[2].rx_wr; tag[2]=dut.rxu[2].rx_mem[0][17:16]; val[2]=dut.rxu[2].rx_mem[0][15:0]; acc[2]=dut.shifter[2][15:0];
    wrc[3]=dut.rxu[3].rx_wr; tag[3]=dut.rxu[3].rx_mem[0][17:16]; val[3]=dut.rxu[3].rx_mem[0][15:0]; acc[3]=dut.shifter[3][15:0];
  end endtask

  // expected per-thread SAMPLE word and echo level
  task chk(input integer t, input [15:0] exp_word, input exp_echo,
           input integer echo_pin); begin
    if (wrc[t] !== 5'd1) begin errors=errors+1;
      $display("  FAIL thread%0d rx_wr=%0d (exp 1 SAMPLE entry)", t, wrc[t]); end
    if (tag[t] !== 2'b01) begin errors=errors+1;
      $display("  FAIL thread%0d tag=%b (exp 01 SAMPLE)", t, tag[t]); end
    if (val[t] !== exp_word) begin errors=errors+1;
      $display("  FAIL thread%0d SAMPLE=%04h (exp %04h)", t, val[t], exp_word); end
    if (acc[t] !== exp_word) begin errors=errors+1;
      $display("  FAIL thread%0d acc(RXLD)=%04h (exp %04h)", t, acc[t], exp_word); end
    if (uo_out[echo_pin] !== exp_echo) begin errors=errors+1;
      $display("  FAIL thread%0d echo uo_out[%0d]=%b (exp %b)", t, echo_pin, uo_out[echo_pin], exp_echo); end
  end endtask

  initial begin
    clr_img;
    // ---- thread0 (page 0): sample pin0(=1) -> echo pin0 ; no marker (owns only pin0) ----
    img[0]=32'h0000001E; img[1]=32'h70100001; img[2]=32'h300000C8; img[3]=32'h40000003;
    img[4]=32'h70300000; img[5]=32'h70000001; img[6]=32'h30000001; img[7]=32'h40000006;
    // ---- thread1 (page 32): sample pin1(=0) -> echo pin1 ; marker pin2 high ----
    img[32]=32'h0000001E; img[33]=32'h70100002; img[34]=32'h300000C8; img[35]=32'h40000003;
    img[36]=32'h70300000; img[37]=32'h70000002; img[38]=32'h12010000;
    img[39]=32'h30000001; img[40]=32'h40000007;
    // ---- thread2 (page 64): sample pin3(=1) -> echo pin3 ; marker pin4 high ----
    img[64]=32'h0000001E; img[65]=32'h70100008; img[66]=32'h300000C8; img[67]=32'h40000003;
    img[68]=32'h70300000; img[69]=32'h70000008; img[70]=32'h14010000;
    img[71]=32'h30000001; img[72]=32'h40000007;
    // ---- thread3 (page 96): sample pin5(=0) -> echo pin5 ; marker pin6 high ----
    img[96]=32'h0000001E; img[97]=32'h70100020; img[98]=32'h300000C8; img[99]=32'h40000003;
    img[100]=32'h70300000; img[101]=32'h70000020; img[102]=32'h16010000;
    img[103]=32'h30000001; img[104]=32'h40000007;

    load128;
    repeat (3000) @(negedge clk);
    snap;               // capture per-thread state while still running (FIFOs not yet cleared)
    running = 0;

    $display("TASK1 4-THREAD CONCURRENT TRANSCEIVER -- per-thread recovered values:");
    $display("  thread0: SAMPLE(pin0)=%04h acc=%04h -> echo uo_out[0]=%b", val[0],acc[0],uo_out[0]);
    $display("  thread1: SAMPLE(pin1)=%04h acc=%04h -> echo uo_out[1]=%b  marker uo_out[2]=%b", val[1],acc[1],uo_out[1],uo_out[2]);
    $display("  thread2: SAMPLE(pin3)=%04h acc=%04h -> echo uo_out[3]=%b  marker uo_out[4]=%b", val[2],acc[2],uo_out[3],uo_out[4]);
    $display("  thread3: SAMPLE(pin5)=%04h acc=%04h -> echo uo_out[5]=%b  marker uo_out[6]=%b", val[3],acc[3],uo_out[5],uo_out[6]);
    $display("  uo_out=%08b (pin7..pin0)", uo_out);

    chk(0, 16'h0001, 1'b1, 0);
    chk(1, 16'h0000, 1'b0, 1);
    chk(2, 16'h0008, 1'b1, 3);
    chk(3, 16'h0000, 1'b0, 5);
    // markers prove the 0-echo threads actually executed
    if (uo_out[2] !== 1'b1) begin errors=errors+1; $display("  FAIL thread1 marker uo_out[2]=%b (exp 1)", uo_out[2]); end
    if (uo_out[4] !== 1'b1) begin errors=errors+1; $display("  FAIL thread2 marker uo_out[4]=%b (exp 1)", uo_out[4]); end
    if (uo_out[6] !== 1'b1) begin errors=errors+1; $display("  FAIL thread3 marker uo_out[6]=%b (exp 1)", uo_out[6]); end
    // no cross-thread leakage: pin7 owned by thread3 but driven by nobody
    if (uo_out[7] !== 1'b0) begin errors=errors+1; $display("  FAIL uo_out[7]=%b (exp 0 -- no thread drives pin7)", uo_out[7]); end
    // cross-independence: thread1 captured 0 even though thread0's pin0 is 1 (checked by val[1])

    if (inv_fail_grant) begin errors=errors+1; $display("  ARBITER FAIL: a WAITPIN thread was granted"); end
    if (inv_fail_idle)  begin errors=errors+1; $display("  ARBITER FAIL: idled with a ready non-WAITPIN thread"); end

    if (errors==0)
      $display("TB_RESULT PASS: 4/4 threads concurrently received + reacted + echoed on their OWN pins, isolated (distinct values 1,0,1,0 echoed correctly; markers prove execution; no pin7 leakage)");
    else
      $display("TB_RESULT FAIL: errors=%0d", errors);
    $finish;
  end
endmodule
