// pe_soc_mt_hs_rx_proto_tb.v -- TWO threads CONCURRENTLY receive a REAL MULTI-BIT
// protocol frame on their OWN input pins, host-decode each, assert correct + isolated.
// This is the headline new-capability test: not the echo-a-single-bit demo, but two
// full byte-wide protocol frames decoded at once by independent threads on one die.
//
//   thread0  <= UART-8N1 byte on its OWNED pin0 (ui_in[0], own(0)=0x0001):
//              firmware TSTAMPs the start-bit falling edge, then SAMPLE-walks the 8
//              bit-centres (LOAD 110 ; SAMPLE ; (LOAD 40 ; SAMPLE) x7) -- the SAME
//              SAMPLE-walk the shipped single-thread receiver uses (rtl/pe_soc_a3_tb.v
//              against src/pe_soc.v). Captured bits (LSB-first) reconstruct the byte.
//   thread3  <= clocked/SPI byte on its OWNED pins (own(3)=0x00E0): pin6 = SCK,
//              pin5 = MOSI. firmware TSTAMPs the first SCK rising edge, then SAMPLEs
//              the MOSI line ON each SCK edge (LOAD 70 ; SAMPLE ; (LOAD 40 ; SAMPLE) x7).
//              Captured bits (MSB-first) reconstruct the byte.
//
//   Both waveforms are driven AT ONCE, timed against the shared time base dut.tb, so
//   the two receivers run concurrently. Timing model matches src/pe_soc.v exactly:
//   SAMPLE key = (per-thread now) + LOAD delta; `now` and tb both anchored at 0 when the
//   first appointment is inserted; capture is of the 2-FF-synchronised pin (pin_s2),
//   masked to own(t) so a thread can only ever see ITS OWN pins.
//
//   Isolation is proven three ways:
//     (1) each captured SAMPLE word carries ONLY the thread's owned bit (no foreign pin),
//     (2) the recovered UART byte is BIT-IDENTICAL whether thread3's SPI frame is present
//         or absent, and the recovered SPI byte is bit-identical with/without thread0's
//         UART frame (solo vs concurrent),
//     (3) a couple of distinct payload pairs all recover correctly.
//
//   iverilog -g2012 -o X rtl/pe_soc_mt_hs_rx_proto_tb.v src/pe_soc_mt_hs_rx.v \
//            src/sequencer.v src/prog_mem_flop.v src/pifo_headsort_rx.v ; vvp X
`timescale 1ns/1ps
module mt_hs_rx_proto_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, j, k, errors = 0;
  reg running = 0;

  tt_um_barsat_pe_chip_mt_hs_rx dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  reg [31:0] img [0:127];
  task clr_img; begin for (j=0;j<128;j=j+1) img[j]=32'h0; end endtask

  // SPI loader bit (loader clock on ui_in[0], data on ui_in[1]); only while running==0.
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

  // -------- the two protocol frames (driven concurrently, timed against dut.tb) --------
  localparam P = 40, USTART = 50, SDSTART = 50;  // bit period; UART start edge; SPI data window start
  reg [7:0] u_byte, s_byte;     // current payloads
  reg       drive_u, drive_s;   // per-frame enable (for solo/concurrent isolation runs)
  reg [3:0] ubit, sbit;         // current data-bit index within the frame
  // UART-8N1 on pin0 (ui_in[0]); SPI on pin6=SCK (ui_in[6]), pin5=MOSI (ui_in[5]).
  always @(posedge clk) if (running) begin
    ui_in[3] <= 1'b1;                    // keep run asserted
    ui_in[2] <= 1'b0;                    // host_cs idle
    ui_in[1] <= 1'b0;
    ui_in[4] <= 1'b0; ui_in[7] <= 1'b0;
    // ---- thread0: UART-8N1, LSB-first, idle-high ----
    if (!drive_u)                             ui_in[0] <= 1'b1;             // line idle
    else if (dut.tb < USTART)                 ui_in[0] <= 1'b1;             // idle high
    else if (dut.tb < USTART + P)             ui_in[0] <= 1'b0;             // start bit (falling @USTART)
    else if (dut.tb < USTART + P + 8*P) begin                              // 8 data bits
      ubit = (dut.tb - USTART - P) / P;
      ui_in[0] <= u_byte[ubit];
    end else                                  ui_in[0] <= 1'b1;             // stop/idle
    // ---- thread3: clocked byte, MSB-first; SCK on pin6, MOSI on pin5 ----
    if (!drive_s) begin ui_in[5] <= 1'b0; ui_in[6] <= 1'b0; end
    else if (dut.tb < SDSTART || dut.tb >= SDSTART + 8*P) begin
      ui_in[5] <= 1'b0; ui_in[6] <= 1'b0;                                  // idle (SCK low, MOSI low)
    end else begin
      sbit = (dut.tb - SDSTART) / P;                                       // window index 0..7
      ui_in[5] <= s_byte[7 - sbit];                                        // MOSI = MSB-first bit, held across window
      // SCK: low first half, high second half -> rising edge at window centre (SDSTART+P/2 + k*P)
      ui_in[6] <= (((dut.tb - SDSTART) % P) >= (P/2)) ? 1'b1 : 1'b0;
    end
  end

  // ---- arbiter invariants (every cycle while running+started) ----
  reg inv_fail_grant = 0, inv_fail_idle = 0;
  always @(posedge clk) if (running && dut.started) begin
    if (dut.grant_ok && dut.is_waitpin[dut.cur])       inv_fail_grant <= 1'b1;
    if (!dut.grant_ok && (dut.is_waitpin !== 4'b1111)) inv_fail_idle  <= 1'b1;
  end

  // ---- program builders ----
  localparam [31:0] TSTAMP0_FALL = 32'h70200001; // op7 kind=10 edge=fall pin0 (UART start)
  localparam [31:0] SAMPLE0      = 32'h70100001; // op7 kind=01 mask pin0
  localparam [31:0] TSTAMP6_RISE = 32'h70210040; // op7 kind=10 edge=rise pin6 (SCK)
  localparam [31:0] SAMPLE5      = 32'h70100020; // op7 kind=01 mask pin5
  localparam [31:0] LOAD40       = 32'h00000028;
  localparam [31:0] SPIN_SETC    = 32'h30000001; // SETC c0,1
  // thread0 page 0 UART receiver
  task prog_uart; begin
    img[0] = TSTAMP0_FALL;
    img[1] = 32'h0000006E;                 // LOAD 110 (to first UART bit-centre)
    img[2] = SAMPLE0;
    for (k=0;k<7;k=k+1) begin img[3+2*k]=LOAD40; img[4+2*k]=SAMPLE0; end
    img[17] = SPIN_SETC; img[18] = 32'h40000011; // spin @ local 17
  end endtask
  // thread0 page 0 spin (receiver disabled -- used when checking thread3 alone)
  task prog_t0_spin; begin img[0]=SPIN_SETC; img[1]=32'h40000000; end endtask
  // thread3 page 96 SPI receiver (SCK edge-timestamp + MOSI sample-walk)
  task prog_spi; begin
    img[96] = TSTAMP6_RISE;
    img[97] = 32'h00000046;                // LOAD 70 (to first SCK-edge sample)
    img[98] = SAMPLE5;
    for (k=0;k<7;k=k+1) begin img[99+2*k]=LOAD40; img[100+2*k]=SAMPLE5; end
    img[113] = SPIN_SETC; img[114] = 32'h40000011; // spin @ local 17
  end endtask
  task prog_t3_spin; begin img[96]=SPIN_SETC; img[97]=32'h40000000; end endtask
  // threads 1,2 always spin
  task prog_idle12; begin
    img[32]=SPIN_SETC; img[33]=32'h40000000;
    img[64]=SPIN_SETC; img[65]=32'h40000000;
  end endtask

  // ---- recovered-value capture ----
  reg [7:0]  rec_u, rec_s;
  reg [1:0]  ts0_tag, ts3_tag;
  reg [15:0] ts0_val, ts3_val;
  reg [4:0]  wr0, wr3;
  reg        leak_u, leak_s;

  // Scan the whole FIFO: SAMPLE (tag 01) entries are the data bits in order; the single
  // TSTAMP (tag 10) is the captured edge time, wherever it falls in the stream. (The SCK
  // edge TSTAMP can land AFTER the first scheduled sample, so its FIFO slot is not fixed.)
  integer ns0, ns3;
  task snap_thread0; begin
    wr0 = dut.rxu[0].rx_wr; ts0_tag = 2'b00; ts0_val = 16'b0;
    rec_u = 8'b0; leak_u = 1'b0; ns0 = 0;
    for (k=0;k<wr0;k=k+1) begin
      if (dut.rxu[0].rx_mem[k][17:16] == 2'b01) begin       // SAMPLE (data bit)
        rec_u[ns0] = dut.rxu[0].rx_mem[k][0];               // LSB-first
        if ((dut.rxu[0].rx_mem[k][15:0] & 16'hFFFE) != 0) leak_u = 1'b1; // only pin0 allowed
        ns0 = ns0 + 1;
      end else if (dut.rxu[0].rx_mem[k][17:16] == 2'b10) begin
        ts0_tag = 2'b10; ts0_val = dut.rxu[0].rx_mem[k][15:0];
      end
    end
  end endtask
  task snap_thread3; begin
    wr3 = dut.rxu[3].rx_wr; ts3_tag = 2'b00; ts3_val = 16'b0;
    rec_s = 8'b0; leak_s = 1'b0; ns3 = 0;
    for (k=0;k<wr3;k=k+1) begin
      if (dut.rxu[3].rx_mem[k][17:16] == 2'b01) begin       // SAMPLE (data bit)
        rec_s = {rec_s[6:0], dut.rxu[3].rx_mem[k][5]};      // MSB-first
        if ((dut.rxu[3].rx_mem[k][15:0] & 16'hFFDF) != 0) leak_s = 1'b1; // only pin5 allowed
        ns3 = ns3 + 1;
      end else if (dut.rxu[3].rx_mem[k][17:16] == 2'b10) begin
        ts3_tag = 2'b10; ts3_val = dut.rxu[3].rx_mem[k][15:0];
      end
    end
  end endtask

  // run one scenario; captures land in rec_u/rec_s + the ts/wr/leak regs
  task run_scenario(input [7:0] ub, input [7:0] sb, input du, input ds);
  begin
    clr_img; prog_idle12;
    if (du) prog_uart; else prog_t0_spin;
    if (ds) prog_spi;  else prog_t3_spin;
    u_byte = ub; s_byte = sb; drive_u = du; drive_s = ds;
    load128;
    repeat (3000) @(negedge clk);
    snap_thread0; snap_thread3;         // snapshot while still running (FIFOs intact)
    running = 0;
  end endtask

  // ---- checks ----
  task chk_uart(input [7:0] exp); begin
    if (wr0 !== 5'd9) begin errors=errors+1; $display("  FAIL thread0 rx_wr=%0d (exp 9: 1 TSTAMP + 8 SAMPLE)", wr0); end
    if (ns0 !== 8) begin errors=errors+1; $display("  FAIL thread0 SAMPLE count=%0d (exp 8)", ns0); end
    if (ts0_tag !== 2'b10) begin errors=errors+1; $display("  FAIL thread0 no start-edge TSTAMP captured"); end
    if (ts0_val < 50 || ts0_val > 58) begin errors=errors+1; $display("  FAIL thread0 start-edge TSTAMP=%0d (exp ~52)", ts0_val); end
    if (leak_u) begin errors=errors+1; $display("  FAIL thread0 captured a foreign pin (leak)"); end
    if (rec_u !== exp) begin errors=errors+1; $display("  FAIL thread0 UART byte 0x%02X (exp 0x%02X)", rec_u, exp); end
  end endtask
  task chk_spi(input [7:0] exp); begin
    if (wr3 !== 5'd9) begin errors=errors+1; $display("  FAIL thread3 rx_wr=%0d (exp 9: 1 TSTAMP + 8 SAMPLE)", wr3); end
    if (ns3 !== 8) begin errors=errors+1; $display("  FAIL thread3 SAMPLE count=%0d (exp 8)", ns3); end
    if (ts3_tag !== 2'b10) begin errors=errors+1; $display("  FAIL thread3 no SCK-edge TSTAMP captured"); end
    if (ts3_val < 70 || ts3_val > 82) begin errors=errors+1; $display("  FAIL thread3 SCK-edge TSTAMP=%0d (exp ~73)", ts3_val); end
    if (leak_s) begin errors=errors+1; $display("  FAIL thread3 captured a foreign pin (leak)"); end
    if (rec_s !== exp) begin errors=errors+1; $display("  FAIL thread3 SPI byte 0x%02X (exp 0x%02X)", rec_s, exp); end
  end endtask

  reg [7:0] uA, sA, uB, sB;  // solo-run snapshots for the isolation comparison
  initial begin
    $display("TASK1  TWO THREADS CONCURRENTLY RECEIVE REAL MULTI-BIT PROTOCOL FRAMES");
    $display("       (thread0 = UART-8N1 on pin0 ; thread3 = clocked/SPI byte on pin6/pin5)");

    // ===== payload pair #1 : concurrent =====
    run_scenario(8'h53, 8'hA5, 1'b1, 1'b1);
    $display("  [pair1 concurrent] thread0 UART start-TSTAMP@%0d  byte=0x%02X (exp 0x53)", ts0_val, rec_u);
    $display("                     thread3 SCK   start-TSTAMP@%0d  byte=0x%02X (exp 0xA5)", ts3_val, rec_s);
    chk_uart(8'h53); chk_spi(8'hA5);
    uA = rec_u; sA = rec_s;

    // ===== payload pair #2 : concurrent (second payload) =====
    run_scenario(8'h2C, 8'hC3, 1'b1, 1'b1);
    $display("  [pair2 concurrent] thread0 UART byte=0x%02X (exp 0x2C)   thread3 SPI byte=0x%02X (exp 0xC3)", rec_u, rec_s);
    chk_uart(8'h2C); chk_spi(8'hC3);

    // ===== isolation: thread0 ALONE (no SPI frame) =====
    run_scenario(8'h53, 8'hA5, 1'b1, 1'b0);
    $display("  [thread0 solo]     thread0 UART byte=0x%02X (exp 0x53, thread3 frame ABSENT)", rec_u);
    chk_uart(8'h53);
    uB = rec_u;

    // ===== isolation: thread3 ALONE (no UART frame) =====
    run_scenario(8'h53, 8'hA5, 1'b0, 1'b1);
    $display("  [thread3 solo]     thread3 SPI  byte=0x%02X (exp 0xA5, thread0 frame ABSENT)", rec_s);
    chk_spi(8'hA5);
    sB = rec_s;

    // ===== isolation assertion: solo == concurrent (bit-identical) =====
    if (uA !== uB) begin errors=errors+1;
      $display("  FAIL UART byte differs concurrent(0x%02X) vs solo(0x%02X) -- thread3 perturbed thread0", uA, uB); end
    if (sA !== sB) begin errors=errors+1;
      $display("  FAIL SPI byte differs concurrent(0x%02X) vs solo(0x%02X) -- thread0 perturbed thread3", sA, sB); end
    else $display("  ISOLATION: UART 0x%02X (concurrent) == 0x%02X (solo) ; SPI 0x%02X == 0x%02X -- neither thread perturbs the other", uA, uB, sA, sB);

    if (inv_fail_grant) begin errors=errors+1; $display("  ARBITER FAIL: a WAITPIN thread was granted"); end
    if (inv_fail_idle)  begin errors=errors+1; $display("  ARBITER FAIL: idled with a ready non-WAITPIN thread"); end

    if (errors==0)
      $display("TB_RESULT PASS: two threads concurrently received+decoded real multi-bit protocol frames (UART 0x53/0x2C + clocked 0xA5/0xC3) on their OWN pins, each correct and isolated (owned-bit-only capture; solo==concurrent bit-identical)");
    else
      $display("TB_RESULT FAIL: errors=%0d", errors);
    $finish;
  end
endmodule
