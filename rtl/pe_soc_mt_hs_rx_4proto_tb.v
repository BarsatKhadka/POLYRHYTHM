// pe_soc_mt_hs_rx_4proto_tb.v -- THE HEADLINE DEMO: all FOUR threads of the
// transceiver concurrently RECEIVE FOUR DIFFERENT real protocol CLASSES, each on
// its OWN input pins, each host-decoded off its own RX FIFO, each isolated.
//
// This is the "four independent transceivers, four protocols at once" showcase: not
// one receiver time-shared, but four edge-capture + 16-entry RX-FIFO units running
// concurrently on one die, one per thread, confined to that thread's ownership own(t).
//
//   thread0 -- UART-8N1 (async serial)         on pin0  (own(0)=0x0001)
//              TSTAMP the start-bit FALLING edge, then SAMPLE-walk the 8 bit-centres
//              (LOAD 110 ; SAMPLE ; (LOAD 40 ; SAMPLE) x7). LSB-first -> byte.
//   thread1 -- SPI / clocked mode-0            on pin2=SCK, pin1=MOSI (own(1)=0x0006)
//              TSTAMP the first SCK RISING edge, then SAMPLE MOSI on each SCK second-half
//              (LOAD 70 ; SAMPLE ; (LOAD 40 ; SAMPLE) x7). MSB-first -> byte.
//   thread2 -- Manchester / line-coded (10BASE-T class) on pin4 (own(2)=0x0018)
//              IEEE-802.3 convention: mid-bit transition, 2nd-half level == data bit.
//              A leading start bit (=1) gives a guaranteed low->high mid-bit edge;
//              TSTAMP that RISING mid-bit edge, then SAMPLE the 2nd-half centre of each
//              data bit (LOAD 120 ; SAMPLE ; (LOAD 40 ; SAMPLE) x7). LSB-first -> byte.
//              NOTE: Manchester data is on pin4 (not pin3): pin3 == ui_in[3] is the
//              chip RUN line, so only pin4 of own(2) is usable for a data waveform.
//   thread3 -- pulse-width-coded (DShot / servo class)  on pin5 (own(3)=0x00E0)
//              Each bit cell starts high; a '1' holds high ~75% of the cell, a '0' ~30%.
//              TSTAMP the first RISING edge (frame start), then SAMPLE each cell at a
//              ~50% threshold point that only a wide '1' pulse still reaches high
//              (LOAD 70 ; SAMPLE ; (LOAD 40 ; SAMPLE) x7). LSB-first -> byte.
//              HONEST NOTE: the full DShot decode measures the high-width by TSTAMPing
//              BOTH the rising and the falling edge of every bit and subtracting. That
//              needs 2 re-armed TSTAMPs + waits per bit, which does not fit alongside an
//              8-bit frame in a 32-word thread program. We therefore recover the width
//              with a SINGLE threshold sample per bit (the sample lands high iff the
//              high-pulse is wide) -- a genuine pulse-width decode (the bit is read from
//              the pulse WIDTH, via a width threshold), just via one sample instead of
//              an edge-pair subtraction. Still a distinct protocol CLASS (pulse-width),
//              still 8 bits, still running at once with the other three.
//
//   All four waveforms are driven CONCURRENTLY against the shared time base dut.tb, each
//   carrying DIFFERENT data. Each thread host-decodes off dut.rxu[t].rx_mem (hierarchical,
//   like the other rx TBs). Isolation is proven two ways:
//     (1) each captured SAMPLE word carries ONLY that thread's owned data bit (no foreign
//         pin ever appears -- owned-bit-only capture), and
//     (2) each thread's recovered payload is BIT-IDENTICAL whether it runs SOLO (the other
//         three frames absent) or CONCURRENT (all four frames at once) -- no cross-thread
//         perturbation. Two payload sets are exercised.
//
//   iverilog -g2012 -o X rtl/pe_soc_mt_hs_rx_4proto_tb.v src/pe_soc_mt_hs_rx.v \
//            src/sequencer.v src/prog_mem_flop.v src/pifo_headsort_rx.v ; vvp X
`timescale 1ns/1ps
module mt_hs_rx_4proto_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, k, errors = 0;
  reg running = 0;

  tt_um_barsat_pe_chip_mt_hs_rx dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  reg [31:0] img [0:127];
  task clr_img; begin for (k=0;k<128;k=k+1) img[k]=32'h0; end endtask

  // SPI host-loader bit (loader clock ui_in[0], data ui_in[1]); only while running==0.
  task spi_bit(input b); begin
    ui_in[1] = b; @(negedge clk); ui_in[0] = 1;
    repeat (3) @(negedge clk); ui_in[0] = 0; repeat (3) @(negedge clk);
  end endtask

  task load128; begin
    running = 0;
    rst_n = 0; ui_in = 8'b0; ui_in[2] = 1;              // host_cs=1 (deselect) during reset
    repeat (4) @(negedge clk); rst_n = 1; ui_in[2] = 0;
    for (wi = 0; wi < 128; wi = wi + 1)
      for (bi = 31; bi >= 0; bi = bi - 1) spi_bit(img[wi][bi]);
    ui_in = 8'b0;
    repeat (4) @(negedge clk);
    running = 1;
    @(negedge clk);
  end endtask

  // ---------------- the four protocol frames (driven concurrently vs dut.tb) ----------
  localparam P    = 40;     // common bit period (clock-cycle units of the time base tb)
  localparam USTART = 50;   // UART start-bit falling edge
  localparam SSTART = 50;   // SPI first-SCK-rise anchor (first rise at SSTART+P/2 = 70)
  localparam MSTART = 50;   // Manchester start-bit cell start (mid-bit rise at MSTART+P/2 = 70)
  localparam PSTART = 50;   // PWM frame start (first rising edge of bit0 cell)
  localparam PWHI1 = 30;    // '1' high-width within a PWM cell (75% of P)
  localparam PWHI0 = 12;    // '0' high-width within a PWM cell (30% of P)
  reg [7:0] u_byte, s_byte, m_byte, p_byte;   // current payloads
  reg       drive_u, drive_s, drive_m, drive_p;
  integer   ubit, sbit, mbit, mhalf, pbit, pcell, pwid;

  always @(posedge clk) if (running) begin
    ui_in[3] <= 1'b1;                    // RUN held asserted (pin3 is the run line)
    ui_in[6] <= 1'b0; ui_in[7] <= 1'b0;  // thread3 unused owned pins idle

    // ---- thread0: UART-8N1 on pin0, LSB-first, idle-high ----
    if (!drive_u || dut.tb < USTART)          ui_in[0] <= 1'b1;             // idle high
    else if (dut.tb < USTART + P)             ui_in[0] <= 1'b0;             // start bit (falls @USTART)
    else if (dut.tb < USTART + P + 8*P) begin                              // 8 data bits
      ubit = (dut.tb - USTART - P) / P;
      ui_in[0] <= u_byte[ubit];
    end else                                  ui_in[0] <= 1'b1;             // stop/idle

    // ---- thread1: SPI/clocked mode-0, MSB-first; SCK=pin2, MOSI=pin1 ----
    if (!drive_s || dut.tb < SSTART || dut.tb >= SSTART + 8*P) begin
      ui_in[1] <= 1'b0; ui_in[2] <= 1'b0;                                  // idle (MOSI low, SCK low)
    end else begin
      sbit = (dut.tb - SSTART) / P;                                        // SCK window 0..7
      ui_in[1] <= s_byte[7 - sbit];                                        // MOSI = MSB-first, held across window
      ui_in[2] <= (((dut.tb - SSTART) % P) >= (P/2)) ? 1'b1 : 1'b0;        // SCK rises at window centre
    end

    // ---- thread2: Manchester on pin4, 802.3 (2nd-half level == bit), LSB-first ----
    // leading start bit (=1): first half low, second half high -> guaranteed mid-bit rise.
    if (!drive_m || dut.tb < MSTART)          ui_in[4] <= 1'b0;            // idle low
    else if (dut.tb < MSTART + P)                                         // start bit (=1)
      ui_in[4] <= ((dut.tb - MSTART) >= (P/2)) ? 1'b1 : 1'b0;             //   rising mid-edge @MSTART+P/2
    else if (dut.tb < MSTART + P + 8*P) begin                             // 8 data bits
      mbit  = (dut.tb - MSTART - P) / P;
      mhalf = ((dut.tb - MSTART - P) % P) >= (P/2);                        // 0=first half, 1=second half
      ui_in[4] <= mhalf ? m_byte[mbit] : ~m_byte[mbit];                    // 2nd-half level carries the bit
    end else                                  ui_in[4] <= 1'b0;            // idle low

    // ---- thread3: pulse-width-coded (DShot/servo class) on pin5, LSB-first ----
    // each bit cell starts high; high-width encodes the bit; '1' wide, '0' narrow.
    if (!drive_p || dut.tb < PSTART || dut.tb >= PSTART + 8*P) ui_in[5] <= 1'b0;  // idle low
    else begin
      pcell = (dut.tb - PSTART) / P;                                       // bit cell 0..7
      pwid  = p_byte[pcell] ? PWHI1 : PWHI0;                               // high-width for this bit
      ui_in[5] <= (((dut.tb - PSTART) % P) < pwid) ? 1'b1 : 1'b0;          // high for pwid, then low
    end
  end

  // ---- arbiter invariants (every cycle while running+started) ----
  reg inv_fail_grant = 0, inv_fail_idle = 0;
  always @(posedge clk) if (running && dut.started) begin
    if (dut.grant_ok && dut.is_waitpin[dut.cur])       inv_fail_grant <= 1'b1;
    if (!dut.grant_ok && (dut.is_waitpin !== 4'b1111)) inv_fail_idle  <= 1'b1;
  end

  // ---------------- per-thread receiver programs (one 32-word page each) ---------------
  // op7 SETM-family: kind in flags[5:4] (SAMPLE=01 -> word bit20 ; TSTAMP=10 -> word bit21),
  // TSTAMP edge rising = flags[0] -> word bit16. operand[15:0] = pin mask / watched onehot.
  localparam [31:0] TSTAMP0_FALL = 32'h70200001; // pin0 falling (UART start)
  localparam [31:0] SAMPLE0      = 32'h70100001; // mask pin0
  localparam [31:0] TSTAMP2_RISE = 32'h70210004; // pin2 rising (SPI SCK)
  localparam [31:0] SAMPLE1      = 32'h70100002; // mask pin1 (MOSI)
  localparam [31:0] TSTAMP4_RISE = 32'h70210010; // pin4 rising (Manchester mid-bit)
  localparam [31:0] SAMPLE4      = 32'h70100010; // mask pin4
  localparam [31:0] TSTAMP5_RISE = 32'h70210020; // pin5 rising (PWM frame start)
  localparam [31:0] SAMPLE5      = 32'h70100020; // mask pin5
  localparam [31:0] LOAD40  = 32'h00000028, LOAD70  = 32'h00000046;
  localparam [31:0] LOAD110 = 32'h0000006E, LOAD120 = 32'h00000078;
  localparam [31:0] SETC    = 32'h30000001, BRNZ17  = 32'h40000011; // spin @ local 17

  // generic receiver page builder: TSTAMP ; LOAD d0 ; SAMPLE ; (LOAD40 ; SAMPLE) x7 ; spin
  task build_rx(input integer base, input [31:0] tstamp, input [31:0] load0, input [31:0] sample);
    integer j;
    begin
      img[base+0] = tstamp;
      img[base+1] = load0;
      img[base+2] = sample;
      for (j=0;j<7;j=j+1) begin img[base+3+2*j]=LOAD40; img[base+4+2*j]=sample; end
      img[base+17] = SETC; img[base+18] = BRNZ17;
    end
  endtask
  task build_spin(input integer base); begin img[base+0]=SETC; img[base+1]=BRNZ17; img[base+2]=32'h0; end endtask

  // ---------------- recovered-value capture (host-decode off each RX FIFO) -------------
  reg [7:0]  rec_u, rec_s, rec_m, rec_p;
  reg [15:0] ts_u, ts_s, ts_m, ts_p;
  reg        tag_u, tag_s, tag_m, tag_p;          // a TSTAMP word was captured
  reg [4:0]  wr_u, wr_s, wr_m, wr_p;              // FIFO occupancy
  integer    ns_u, ns_s, ns_m, ns_p;             // SAMPLE count
  reg        leak_u, leak_s, leak_m, leak_p;     // any foreign pin captured

  // Scan a thread's FIFO: SAMPLE (tag01) words are data bits in order; TSTAMP (tag10) is
  // the captured edge time, wherever it lands in the stream.
  task snap(input [1:0] t, input integer bitpos, input log8_msb, input [15:0] own_other);
    integer i; reg [17:0] w; reg [4:0] wr; reg [7:0] rec; reg [15:0] ts;
    reg tg, lk; integer ns;
    begin
      case (t)
        2'd0: wr = dut.rxu[0].rx_wr; 2'd1: wr = dut.rxu[1].rx_wr;
        2'd2: wr = dut.rxu[2].rx_wr; default: wr = dut.rxu[3].rx_wr;
      endcase
      rec = 8'b0; ts = 16'b0; tg = 1'b0; lk = 1'b0; ns = 0;
      for (i=0;i<wr;i=i+1) begin
        case (t)
          2'd0: w = dut.rxu[0].rx_mem[i]; 2'd1: w = dut.rxu[1].rx_mem[i];
          2'd2: w = dut.rxu[2].rx_mem[i]; default: w = dut.rxu[3].rx_mem[i];
        endcase
        if (w[17:16] == 2'b01) begin                         // SAMPLE (data bit)
          if (log8_msb) rec = {rec[6:0], w[bitpos]};         // MSB-first
          else          rec[ns] = w[bitpos];                 // LSB-first
          if ((w[15:0] & own_other) != 0) lk = 1'b1;         // foreign/other-owned pin captured?
          ns = ns + 1;
        end else if (w[17:16] == 2'b10) begin                // TSTAMP (edge time)
          tg = 1'b1; ts = w[15:0];
        end
      end
      case (t)
        2'd0: begin wr_u=wr; rec_u=rec; ts_u=ts; tag_u=tg; leak_u=lk; ns_u=ns; end
        2'd1: begin wr_s=wr; rec_s=rec; ts_s=ts; tag_s=tg; leak_s=lk; ns_s=ns; end
        2'd2: begin wr_m=wr; rec_m=rec; ts_m=ts; tag_m=tg; leak_m=lk; ns_m=ns; end
        default: begin wr_p=wr; rec_p=rec; ts_p=ts; tag_p=tg; leak_p=lk; ns_p=ns; end
      endcase
    end
  endtask

  // own_other = owned pins of a thread EXCEPT its data pin (must never be captured):
  //   thread0 own 0x0001 data pin0 -> other 0x0000 ; check against all non-data = 0xFFFE
  //   thread1 own 0x0006 data pin1 -> other 0x0004 (pin2 SCK) ; check 0xFFFD
  //   thread2 own 0x0018 data pin4 -> other 0x0008 (pin3 run) ; check 0xFFEF
  //   thread3 own 0x00E0 data pin5 -> other 0x00C0 (pin6,7)  ; check 0xFFDF
  task snap_all; begin
    snap(2'd0, 0, 1'b0, 16'hFFFE);
    snap(2'd1, 1, 1'b1, 16'hFFFD);
    snap(2'd2, 4, 1'b0, 16'hFFEF);
    snap(2'd3, 5, 1'b0, 16'hFFDF);
  end endtask

  // run one scenario: all four RX programs loaded; drive flags gate which frames appear.
  task run_scenario(input [7:0] ub, input [7:0] sb, input [7:0] mb, input [7:0] pb,
                    input du, input ds, input dm, input dp);
  begin
    clr_img;
    build_rx(0,  TSTAMP0_FALL, LOAD110, SAMPLE0);   // thread0 UART
    build_rx(32, TSTAMP2_RISE, LOAD70,  SAMPLE1);   // thread1 SPI
    build_rx(64, TSTAMP4_RISE, LOAD120, SAMPLE4);   // thread2 Manchester
    build_rx(96, TSTAMP5_RISE, LOAD70,  SAMPLE5);   // thread3 PWM
    u_byte=ub; s_byte=sb; m_byte=mb; p_byte=pb;
    drive_u=du; drive_s=ds; drive_m=dm; drive_p=dp;
    load128;
    repeat (2000) @(negedge clk);
    snap_all;                                        // snapshot while running (FIFOs intact)
    running = 0;
  end endtask

  // ---- per-protocol checks ----
  task chk(input [1:0] t, input [7:0] exp, input [15:0] ts_lo, input [15:0] ts_hi,
           input [8*12-1:0] name);
    reg [4:0] wr; reg [7:0] rec; reg [15:0] ts; reg tg, lk; integer ns;
    begin
      case (t)
        2'd0: begin wr=wr_u; rec=rec_u; ts=ts_u; tg=tag_u; lk=leak_u; ns=ns_u; end
        2'd1: begin wr=wr_s; rec=rec_s; ts=ts_s; tg=tag_s; lk=leak_s; ns=ns_s; end
        2'd2: begin wr=wr_m; rec=rec_m; ts=ts_m; tg=tag_m; lk=leak_m; ns=ns_m; end
        default: begin wr=wr_p; rec=rec_p; ts=ts_p; tg=tag_p; lk=leak_p; ns=ns_p; end
      endcase
      if (wr !== 5'd9) begin errors=errors+1; $display("  FAIL %0s rx_wr=%0d (exp 9: 1 TSTAMP + 8 SAMPLE)", name, wr); end
      if (ns !== 8)    begin errors=errors+1; $display("  FAIL %0s SAMPLE count=%0d (exp 8)", name, ns); end
      if (!tg)         begin errors=errors+1; $display("  FAIL %0s no edge TSTAMP captured", name); end
      if (ts < ts_lo || ts > ts_hi) begin errors=errors+1; $display("  FAIL %0s TSTAMP=%0d (exp %0d..%0d)", name, ts, ts_lo, ts_hi); end
      if (lk)          begin errors=errors+1; $display("  FAIL %0s captured a foreign pin (leak)", name); end
      if (rec !== exp) begin errors=errors+1; $display("  FAIL %0s byte 0x%02X (exp 0x%02X)", name, rec, exp); end
    end
  endtask

  reg [7:0] uA, sA, mA, pA;   // concurrent snapshots for the isolation comparison
  initial begin
    $display("FOUR THREADS CONCURRENTLY RECEIVE FOUR DISTINCT PROTOCOL CLASSES");
    $display("  t0=UART-8N1(pin0)  t1=SPI/clocked(pin2=SCK,pin1=MOSI)  t2=Manchester(pin4)  t3=pulse-width/DShot(pin5)");

    // ===== payload set #1 : all four concurrent =====
    run_scenario(8'h53, 8'hA5, 8'h3C, 8'h9B, 1'b1,1'b1,1'b1,1'b1);
    $display("  [SET1 concurrent]");
    $display("    t0 UART    start-TSTAMP@%0d  byte=0x%02X (exp 0x53)", ts_u, rec_u);
    $display("    t1 SPI     SCK-TSTAMP@%0d    byte=0x%02X (exp 0xA5)", ts_s, rec_s);
    $display("    t2 Manch   mid-TSTAMP@%0d    byte=0x%02X (exp 0x3C)", ts_m, rec_m);
    $display("    t3 PWM     start-TSTAMP@%0d  byte=0x%02X (exp 0x9B)", ts_p, rec_p);
    chk(2'd0, 8'h53, 50, 58, "t0-UART");
    chk(2'd1, 8'hA5, 70, 82, "t1-SPI ");
    chk(2'd2, 8'h3C, 70, 82, "t2-Manch");
    chk(2'd3, 8'h9B, 50, 58, "t3-PWM ");
    uA=rec_u; sA=rec_s; mA=rec_m; pA=rec_p;

    // ===== payload set #2 : all four concurrent (different data) =====
    run_scenario(8'h2C, 8'hC3, 8'hF0, 8'h66, 1'b1,1'b1,1'b1,1'b1);
    $display("  [SET2 concurrent]  t0=0x%02X(exp 2C)  t1=0x%02X(exp C3)  t2=0x%02X(exp F0)  t3=0x%02X(exp 66)",
             rec_u, rec_s, rec_m, rec_p);
    chk(2'd0, 8'h2C, 50, 58, "t0-UART");
    chk(2'd1, 8'hC3, 70, 82, "t1-SPI ");
    chk(2'd2, 8'hF0, 70, 82, "t2-Manch");
    chk(2'd3, 8'h66, 50, 58, "t3-PWM ");

    // ===== isolation: each thread SOLO (its frame only; other three absent) =====
    run_scenario(8'h53, 8'hA5, 8'h3C, 8'h9B, 1'b1,1'b0,1'b0,1'b0);
    $display("  [t0 SOLO]  UART byte=0x%02X (exp 0x53, other 3 frames ABSENT)", rec_u);
    chk(2'd0, 8'h53, 50, 58, "t0-UART");
    if (rec_u !== uA) begin errors=errors+1; $display("  FAIL t0 UART concurrent 0x%02X != solo 0x%02X", uA, rec_u); end

    run_scenario(8'h53, 8'hA5, 8'h3C, 8'h9B, 1'b0,1'b1,1'b0,1'b0);
    $display("  [t1 SOLO]  SPI  byte=0x%02X (exp 0xA5, other 3 frames ABSENT)", rec_s);
    chk(2'd1, 8'hA5, 70, 82, "t1-SPI ");
    if (rec_s !== sA) begin errors=errors+1; $display("  FAIL t1 SPI concurrent 0x%02X != solo 0x%02X", sA, rec_s); end

    run_scenario(8'h53, 8'hA5, 8'h3C, 8'h9B, 1'b0,1'b0,1'b1,1'b0);
    $display("  [t2 SOLO]  Manch byte=0x%02X (exp 0x3C, other 3 frames ABSENT)", rec_m);
    chk(2'd2, 8'h3C, 70, 82, "t2-Manch");
    if (rec_m !== mA) begin errors=errors+1; $display("  FAIL t2 Manch concurrent 0x%02X != solo 0x%02X", mA, rec_m); end

    run_scenario(8'h53, 8'hA5, 8'h3C, 8'h9B, 1'b0,1'b0,1'b0,1'b1);
    $display("  [t3 SOLO]  PWM  byte=0x%02X (exp 0x9B, other 3 frames ABSENT)", rec_p);
    chk(2'd3, 8'h9B, 50, 58, "t3-PWM ");
    if (rec_p !== pA) begin errors=errors+1; $display("  FAIL t3 PWM concurrent 0x%02X != solo 0x%02X", pA, rec_p); end

    if (errors==0)
      $display("  ISOLATION: UART 0x%02X  SPI 0x%02X  Manch 0x%02X  PWM 0x%02X -- each byte bit-identical SOLO vs CONCURRENT; owned-bit-only capture (no leaks)", uA, sA, mA, pA);

    if (inv_fail_grant) begin errors=errors+1; $display("  ARBITER FAIL: a WAITPIN thread was granted"); end
    if (inv_fail_idle)  begin errors=errors+1; $display("  ARBITER FAIL: idled with a ready non-WAITPIN thread"); end

    if (errors==0)
      $display("TB_RESULT PASS: four threads concurrently received+decoded FOUR distinct protocol CLASSES on their OWN pins -- UART-8N1 0x53/0x2C (pin0), SPI/clocked 0xA5/0xC3 (pin2/1), Manchester 0x3C/0xF0 (pin4), pulse-width/DShot 0x9B/0x66 (pin5) -- each correct, owned-bit-only, bit-identical solo==concurrent");
    else
      $display("TB_RESULT FAIL: errors=%0d", errors);
    $finish;
  end
endmodule
