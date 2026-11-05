// pe_soc_mt_hs_rx_tb.v -- INDEPENDENT per-thread ASYNC RECEIVE + REACTIVE execution on
// the real RTL (src/pe_soc_mt_hs_rx.v). Two tests:
//
//  TEST 1 (concurrent independent receive + react):
//    * thread0 arms a TSTAMP (rising) on its OWN input pin0 (ui_in[0]) and timestamps
//      the edge into its own RX FIFO.
//    * thread3 SAMPLEs a bit on its OWN input pin5 (ui_in[5]), RXLDs it back into the
//      datapath, and re-emits it on its OWN output pin5 (uo_out[5]) -- an echo/bridge.
//    Both run at the SAME time on independent per-thread input stimulus. We assert each
//    thread received/reacted correctly AND independently: thread0's timestamp reflects
//    only its pin0 edge, thread3's captured word is exactly its pin5 bit (masked to
//    own(3), so thread0's pin0 activity cannot leak in), and each FIFO holds only its
//    own kind of entry.
//
//  TEST 2 (WAITPIN-skip arbiter, deadlock-free):
//    thread2 parks on a WAITPIN(pin4) while thread0/thread3 emit & spin. We assert the
//    emitting threads still fire (not blocked by the stalled thread), thread2 stays
//    parked until its pin is driven, then resumes and drives uo_out[4] (reactive
//    un-stall). A cycle-by-cycle invariant checks the arbiter never grants a WAITPIN
//    thread and only idles when ALL four are on WAITPIN.
//
//   iverilog -g2012 rtl/pe_soc_mt_hs_rx_tb.v src/pe_soc_mt_hs_rx.v src/sequencer.v \
//            src/prog_mem_flop.v src/pifo_headsort_rx.v
`timescale 1ns/1ps
module mt_hs_rx_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, j, errors = 0;
  integer test = 0;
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

  // Load all 4 x 32-word pages, then hand control of ui_in to the stimulus block (run).
  task load128; begin
    running = 0;
    rst_n = 0; ui_in = 8'b0; ui_in[2] = 1;           // reset + deselect-ish
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < 128; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(img[wi][bi]);
    ui_in = 8'b0;                                     // clean input vector
    repeat (4) @(negedge clk);
    running = 1;                                      // stimulus block now drives ui_in + run
    @(negedge clk);
  end endtask

  // ---- per-thread input stimulus (only active during run) ----
  //  TEST 1: pin5 (thread3 in) held 1; pin0 (thread0 in) rises at tb=40.
  //  TEST 2: pin4 (thread2 WAITPIN line) released (->1) at tb=100.
  always @(posedge clk) if (running) begin
    ui_in[3] <= 1'b1;                 // keep run asserted
    ui_in[2] <= 1'b0;                 // host_cs idle
    ui_in[1] <= 1'b0;
    if (test == 1) begin
      ui_in[5] <= 1'b1;                       // thread3 owned input = logic 1
      ui_in[0] <= (dut.tb >= 40);             // thread0 owned input: rising edge at tb=40
      ui_in[4] <= 1'b0;
    end else begin
      ui_in[0] <= 1'b0;
      ui_in[5] <= 1'b0;
      ui_in[4] <= (dut.tb >= 100);            // thread2 WAITPIN pin4 released at tb=100
    end
  end

  // ---- arbiter invariants (checked every cycle) ----
  //  (i) the arbiter must NEVER grant a thread that is parked on WAITPIN, and
  //  (ii) it may only refuse to grant (grant_ok=0) when ALL four are on WAITPIN.
  // Checked only while running: before run, prog-mem reads are X so the decoded opcode
  // (and thus is_waitpin) is X -- not a real arbiter state.
  reg inv_fail_grant = 0, inv_fail_idle = 0;
  always @(posedge clk) if (running && dut.started) begin
    if (dut.grant_ok && dut.is_waitpin[dut.cur])          inv_fail_grant <= 1'b1;
    if (!dut.grant_ok && (dut.is_waitpin !== 4'b1111))    inv_fail_idle  <= 1'b1;
  end

  // ================= TEST 1 =================
  reg [1:0]  ts_tag; reg [15:0] ts_val;
  reg [1:0]  s3_tag; reg [15:0] s3_val;
  integer    echo5_rose = -1;
  always @(posedge clk) if (running && test==1 && dut.started)
    if (uo_out[5] && echo5_rose < 0) echo5_rose = dut.tb;

  task run_test1; begin
    test = 1;
    clr_img;
    // thread0 (page 0): TSTAMP pin0 rising, then spin
    img[0] = 32'h70210001;   // TSTAMP (kind=10) edge=rising watch=pin0(0x0001)
    img[1] = 32'h30000001;   // SETC c0,1
    img[2] = 32'h40000001;   // BRNZ c0 -> 1 (spin)
    // thread1 (page 1): spin
    img[32] = 32'h30000001; img[33] = 32'h40000000;
    // thread2 (page 2): spin
    img[64] = 32'h30000001; img[65] = 32'h40000000;
    // thread3 (page 3): LOAD 30; SAMPLE pin5; burn 200; RXLD; SETM echo pin5; spin
    img[96]  = 32'h0000001E; // LOAD 30 (SAMPLE delay -> key = now+30)
    img[97]  = 32'h70100020; // SAMPLE (kind=01) mask pin5 (0x0020)
    img[98]  = 32'h300000C8; // SETC c0,200
    img[99]  = 32'h40000003; // BRNZ c0 -> 3 (burn until the sample has fired/pushed)
    img[100] = 32'h70300000; // RXLD (kind=11): acc <- RX head data
    img[101] = 32'h70000020; // SETM DRIVE (kind=00) mask pin5, values = acc -> echo uo_out[5]
    img[102] = 32'h30000001; // SETC c0,1
    img[103] = 32'h40000006; // BRNZ c0 -> 6 (final spin)

    echo5_rose = -1;
    load128;
    repeat (3000) @(negedge clk);
    running = 0;

    // ---- thread0: exactly one TSTAMP entry, timestamp ~ pin0 edge (tb=40, +2 sync) ----
    if (dut.rxu[0].rx_wr !== 5'd1) begin errors=errors+1;
      $display("  T1 FAIL thread0 rx_wr=%0d (exp 1 TSTAMP entry)", dut.rxu[0].rx_wr); end
    ts_tag = dut.rxu[0].rx_mem[0][17:16];
    ts_val = dut.rxu[0].rx_mem[0][15:0];
    if (ts_tag !== 2'b10) begin errors=errors+1;
      $display("  T1 FAIL thread0 tag=%b (exp 10 TSTAMP)", ts_tag); end
    if (ts_val < 40 || ts_val > 48) begin errors=errors+1;
      $display("  T1 FAIL thread0 timestamp=%0d (exp ~42, pin0 edge @tb=40 +sync)", ts_val); end

    // ---- thread3: SAMPLE entry == exactly pin5 bit (0x0020); echoed on uo_out[5] ----
    if (dut.rxu[3].rx_wr !== 5'd1) begin errors=errors+1;
      $display("  T1 FAIL thread3 rx_wr=%0d (exp 1 SAMPLE entry)", dut.rxu[3].rx_wr); end
    s3_tag = dut.rxu[3].rx_mem[0][17:16];
    s3_val = dut.rxu[3].rx_mem[0][15:0];
    if (s3_tag !== 2'b01) begin errors=errors+1;
      $display("  T1 FAIL thread3 tag=%b (exp 01 SAMPLE)", s3_tag); end
    if (s3_val !== 16'h0020) begin errors=errors+1;      // ONLY pin5, nothing from pin0
      $display("  T1 FAIL thread3 sample=%04h (exp 0020 = pin5 only, masked to own(3))", s3_val); end
    if (dut.shifter[3][15:0] !== 16'h0020) begin errors=errors+1;
      $display("  T1 FAIL thread3 acc(RXLD)=%04h (exp 0020)", dut.shifter[3][15:0]); end
    if (uo_out[5] !== 1'b1) begin errors=errors+1;
      $display("  T1 FAIL echo uo_out[5]=%b (exp 1 -- received bit re-emitted)", uo_out[5]); end

    // ---- cross-independence: thread0 FIFO has no SAMPLE, thread3 FIFO has no TSTAMP ----
    if (dut.rxu[0].rx_mem[0][17:16] === 2'b01) begin errors=errors+1;
      $display("  T1 FAIL thread0 captured a SAMPLE (cross-contamination)"); end
    if (dut.rxu[3].rx_mem[0][17:16] === 2'b10) begin errors=errors+1;
      $display("  T1 FAIL thread3 captured a TSTAMP (cross-contamination)"); end
    // echo must only have happened after the sample was received & fed back
    if (echo5_rose >= 0 && echo5_rose < 30) begin errors=errors+1;
      $display("  T1 FAIL echo rose @tb=%0d before the sample fired (tb=30)", echo5_rose); end

    $display("  T1: thread0 TSTAMP=%0d (pin0 edge); thread3 SAMPLE=%04h acc=%04h echo uo_out[5]=%b @tb=%0d",
             ts_val, s3_val, dut.shifter[3][15:0], uo_out[5], echo5_rose);
  end endtask

  // ================= TEST 2 =================
  integer rise0=-1, rise5=-1, rise4=-1;
  always @(posedge clk) if (running && test==2 && dut.started) begin
    if (uo_out[0] && rise0<0) rise0 = dut.tb;
    if (uo_out[5] && rise5<0) rise5 = dut.tb;
    if (uo_out[4] && rise4<0) rise4 = dut.tb;
  end

  task run_test2; begin
    test = 2;
    clr_img;
    // thread0 (page 0): SETP pin0 high, spin
    img[0] = 32'h10010000; img[1] = 32'h30000001; img[2] = 32'h40000001;
    // thread1 (page 1): spin
    img[32] = 32'h30000001; img[33] = 32'h40000000;
    // thread2 (page 2): WAITPIN pin4==1; SETP pin4 high; spin
    img[64] = 32'h64010000; // WAITPIN pin4 == 1
    img[65] = 32'h14010000; // SETP pin4 high
    img[66] = 32'h30000001; img[67] = 32'h40000002; // spin at 2
    // thread3 (page 3): SETP pin5 high, spin
    img[96] = 32'h15010000; img[97] = 32'h30000001; img[98] = 32'h40000001;

    rise0=-1; rise5=-1; rise4=-1;
    load128;
    // let the emitters fire while thread2 is parked on WAITPIN (pin4 still 0 until tb=100)
    repeat (160) @(negedge clk);
    // emitters must have progressed even though thread2 is stalled -> not blocked
    if (uo_out[0] !== 1'b1) begin errors=errors+1;
      $display("  T2 FAIL uo_out[0]=%b while thread2 parked (emitter thread0 blocked?)", uo_out[0]); end
    if (uo_out[5] !== 1'b1) begin errors=errors+1;
      $display("  T2 FAIL uo_out[5]=%b while thread2 parked (emitter thread3 blocked?)", uo_out[5]); end
    // thread2 must NOT have driven pin4 yet (WAITPIN pin4 still low until tb=100)
    if (rise4 >= 0 && rise4 < 100) begin errors=errors+1;
      $display("  T2 FAIL uo_out[4] rose @tb=%0d before WAITPIN pin4 driven (tb=100)", rise4); end
    // now pin4 is being released at tb>=100; give thread2 time to resume + drive
    repeat (600) @(negedge clk);
    running = 0;
    if (uo_out[4] !== 1'b1) begin errors=errors+1;
      $display("  T2 FAIL uo_out[4]=%b -- thread2 never resumed past WAITPIN (starved?)", uo_out[4]); end

    $display("  T2: emitters rise0@%0d rise5@%0d (while t2 parked); t2 resumed -> uo_out[4] rise@%0d",
             rise0, rise5, rise4);
  end endtask

  initial begin
    run_test1;
    run_test2;
    if (inv_fail_grant) begin errors=errors+1;
      $display("  ARBITER FAIL: a WAITPIN thread was granted the issue slot"); end
    if (inv_fail_idle) begin errors=errors+1;
      $display("  ARBITER FAIL: arbiter idled while a non-WAITPIN thread was ready"); end
    if (errors == 0)
      $display("TB_RESULT PASS: per-thread INDEPENDENT async receive+react works on real RTL -- thread0 TSTAMP + thread3 SAMPLE/RXLD/echo concurrent & isolated (masked to own()); WAITPIN-skip arbiter deadlock-free (never grants a parked thread, emitters unblocked, parked thread resumes reactively)");
    else
      $display("TB_RESULT FAIL: errors=%0d", errors);
    $finish;
  end
endmodule
