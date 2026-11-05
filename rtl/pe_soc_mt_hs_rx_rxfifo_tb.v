// pe_soc_mt_hs_rx_rxfifo_tb.v -- ADDITIVE deep coverage of the PER-THREAD RX-CAPTURE FIFO
// in src/pe_soc_mt_hs_rx.v. The committed basket only ever drives a thread's 16-entry RX
// FIFO to <=9 entries with single pushes, leaving the occupancy/full/overflow boundary, the
// RXLD multi-pop pointer, the TSTAMP push index at high wr, and the same-cycle SAMPLE+TSTAMP
// DOUBLE-PUSH (2'b11) path untested. This TB exercises thread0's FIFO (own(0)=pin0) with the
// other three threads spinning, and OBSERVES the FIFO internals hierarchically:
//   PHASE OV  : overflow (push >16 SAMPLEs, never pop)   -> full/overflow/count-width/count-sub
//   PHASE PP  : push then RXLD multi-pop                 -> pop pointer (+1 / !=0 / rd advance)
//   PHASE HI  : TSTAMP push while wr>=8                  -> TSTAMP push index [3:0]
//   PHASE DP  : same-cycle SAMPLE+TSTAMP (2'b11)         -> rx_wr_nxt / room-check / wr+2 / dbl idx
//
//   iverilog -g2012 -o X rtl/pe_soc_mt_hs_rx_rxfifo_tb.v src/pe_soc_mt_hs_rx.v \
//            src/sequencer.v src/prog_mem_flop.v src/pifo_headsort_rx.v ; vvp X
`timescale 1ns/1ps
module mt_hs_rx_rxfifo_tb;
  reg clk = 0, rst_n = 0;
  reg [7:0] ui_in = 0, uio_in = 0;
  wire [7:0] uo_out, uio_out, uio_oe;
  integer wi, bi, j, errors = 0;
  reg running = 0;
  reg drive_edge = 0; integer edge_tb = -1;   // for TSTAMP-edge phases

  tt_um_barsat_pe_chip_mt_hs_rx dut (
    .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in),
    .uio_out(uio_out), .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  always #10 clk = ~clk;

  reg [31:0] img [0:127];
  task clr_img; begin for (j=0;j<128;j=j+1) img[j]=32'h0; end endtask
  function [31:0] loadw(input [15:0] v);        loadw = v;                        endfunction
  function [31:0] sample(input [15:0] mask);    sample = 32'h70100000 | mask;     endfunction
  function [31:0] tstamp_rise(input [15:0] m);  tstamp_rise = 32'h70210000 | m;   endfunction
  function [31:0] setc(input [15:0] n);         setc = 32'h30000000 | n;          endfunction
  function [31:0] brnz(input [8:0] tgt);        brnz = 32'h40000000 | tgt;        endfunction
  localparam [31:0] RXLD = 32'h70300000;
  localparam [31:0] SPINC = 32'h30000001;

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
  end endtask

  // thread0 drives pin0; others spin. pin0 input: low unless we drive a rising edge.
  always @(posedge clk) if (running) begin
    ui_in[3] <= 1'b1;   // run
    ui_in[2] <= 1'b0;   // cs idle
    ui_in[1] <= 1'b0;
    ui_in[0] <= (drive_edge && edge_tb >= 0 && dut.started && dut.tb >= edge_tb) ? 1'b1 : 1'b0;
  end

  task spinpg(input integer b); begin img[b]=SPINC; img[b+1]=brnz(0); end endtask
  task spin123; begin spinpg(32); spinpg(64); spinpg(96); end endtask

  // observation shorthands (thread0 FIFO)
  // use wires for live reads
  wire [4:0]  wr0  = dut.rxu[0].rx_wr;
  wire [4:0]  rd0  = dut.rxu[0].rx_rd;
  wire [4:0]  cnt0 = dut.rxu[0].rx_count;
  wire        ovf0 = dut.rxu[0].rx_overflow;
  wire        full0= dut.rxu[0].rx_full;

  integer all_sample; reg early_ovf;

  // ===================== PHASE OV : overflow =====================
  task phase_ov; begin
    clr_img; spin123;
    // thread0: push SAMPLEs forever (never pop) -> fill to 16 then overflow
    img[0]=setc(16'd40);           // c0 = 40 loop count
    img[1]=loadw(16'd4);
    img[2]=sample(16'h0001);
    img[3]=brnz(9'd1);             // loop back to LOAD
    img[4]=SPINC; img[5]=brnz(9'd4);
    load128;
    // early check: before the FIFO can overflow, rx_overflow must be 0
    repeat (20) @(negedge clk);
    early_ovf = ovf0;
    repeat (4000) @(negedge clk);
    all_sample = 1;
    for (j=0;j<16;j=j+1) if (dut.rxu[0].rx_mem[j][17:16] !== 2'b01) all_sample = 0;
    $display("  [OV] wr=%0d rd=%0d cnt=%0d full=%b ovf=%b early_ovf=%b all16SAMPLE=%b",
             wr0, rd0, cnt0, full0, ovf0, early_ovf, all_sample[0:0]);
    if (early_ovf !== 1'b0) begin errors=errors+1; $display("    FAIL rx_overflow set before any overflow"); end
    if (rd0 !== 5'd0)       begin errors=errors+1; $display("    FAIL rd advanced with no pop"); end
    if (wr0 !== 5'd16)      begin errors=errors+1; $display("    FAIL wr=%0d exp 16 (full should block further pushes)", wr0); end
    if (cnt0 !== 5'd16)     begin errors=errors+1; $display("    FAIL count=%0d exp 16", cnt0); end
    if (full0 !== 1'b1)     begin errors=errors+1; $display("    FAIL full=%b exp 1 at count 16", full0); end
    if (ovf0 !== 1'b1)      begin errors=errors+1; $display("    FAIL overflow=%b exp 1 (SAMPLE push while full)", ovf0); end
    if (all_sample !== 1)   begin errors=errors+1; $display("    FAIL not all 16 slots hold a SAMPLE entry"); end
    running = 0; repeat (4) @(negedge clk);
  end endtask

  // ===================== PHASE PP : push then multi-pop =====================
  reg [4:0] pp_wr, pp_rd, pp_cnt;
  task phase_pp; begin
    clr_img; spin123;
    // thread0: push 6 SAMPLEs, burn so all fire, then RXLD x4 (multi-pop), then spin
    img[0]=setc(16'd5);            // push loop count
    img[1]=loadw(16'd4);
    img[2]=sample(16'h0001);
    img[3]=brnz(9'd1);
    img[4]=setc(16'd40);          // burn so all pushes land
    img[5]=brnz(9'd5);            // self-loop (counts c0 down, then falls through)
    img[6]=setc(16'd3);           // pop loop count
    img[7]=RXLD;
    img[8]=brnz(9'd7);
    img[9]=SPINC; img[10]=brnz(9'd9);
    load128;
    repeat (10000) @(negedge clk);
    pp_wr=wr0; pp_rd=rd0; pp_cnt=cnt0;
    $display("  [PP] wr=%0d rd=%0d cnt=%0d  (expect rd>0, cnt==wr-rd)", pp_wr, pp_rd, pp_cnt);
    if (pp_rd === 5'd0)   begin errors=errors+1; $display("    FAIL rd==0 -> no pop happened (RXLD on non-empty must pop)"); end
    if (pp_wr <= pp_rd)   begin errors=errors+1; $display("    FAIL wr(%0d)<=rd(%0d) nonsensical pointers", pp_wr, pp_rd); end
    if (pp_cnt !== ((pp_wr - pp_rd) & 5'h1f)) begin errors=errors+1;
      $display("    FAIL count(%0d) != wr-rd(%0d) [rx_count must be wr-rd]", pp_cnt, (pp_wr-pp_rd)&5'h1f); end
    running = 0; repeat (4) @(negedge clk);
  end endtask

  // ===================== PHASE HI : TSTAMP push while wr>=8 (and while full) =========
  // prefill `pf` SAMPLEs (no pop), arm a rising-edge TSTAMP on pin0, then drive the edge
  // late (tb>=400) so the TSTAMP pushes at wr=pf.
  reg [4:0] hi_wr; reg [1:0] hi_tag; reg hi_ovf;
  task phase_hi(input integer pf, input dofull); begin
    clr_img; spin123;
    img[0]=setc(pf-1);
    img[1]=loadw(16'd4);
    img[2]=sample(16'h0001);
    img[3]=brnz(9'd1);
    img[4]=tstamp_rise(16'h0001);   // arm edge capture on pin0
    img[5]=SPINC; img[6]=brnz(9'd5);
    drive_edge = 1; edge_tb = 400;   // drive pin0 high late, after prefill + arm
    load128;
    repeat (5000) @(negedge clk);
    hi_wr = wr0; hi_ovf = ovf0; hi_tag = dut.rxu[0].rx_mem[pf][17:16];
    if (!dofull) begin
      $display("  [HI pf=%0d] wr=%0d  rx_mem[%0d].tag=%b (exp 10 TSTAMP)", pf, hi_wr, pf, hi_tag);
      if (hi_wr !== (pf[4:0]+5'd1)) begin errors=errors+1; $display("    FAIL wr=%0d exp %0d (TSTAMP push)", hi_wr, pf+1); end
      if (hi_tag !== 2'b10) begin errors=errors+1; $display("    FAIL rx_mem[%0d].tag=%b exp 10 (TSTAMP index wrong)", pf, hi_tag); end
      if (dut.rxu[0].rx_mem[pf-8][17:16] !== 2'b01) begin errors=errors+1;
        $display("    FAIL slot %0d corrupted (TSTAMP wrote low-index slot)", pf-8); end
    end else begin
      $display("  [HIFULL pf=%0d] wr=%0d ovf=%b (exp wr 16, ovf 1 from TSTAMP-while-full)", pf, hi_wr, hi_ovf);
      if (hi_wr !== 5'd16) begin errors=errors+1; $display("    FAIL wr=%0d exp 16", hi_wr); end
      if (hi_ovf !== 1'b1) begin errors=errors+1; $display("    FAIL ovf=%b exp 1 (TSTAMP push while full)", hi_ovf); end
    end
    drive_edge = 0; running = 0; repeat (4) @(negedge clk);
  end endtask

  // ===================== PHASE DP : same-cycle SAMPLE+TSTAMP (2'b11) ==================
  integer Pcfg; reg dp_mon = 0; integer cal_firetb; integer dp_off;
  reg dp_seen; reg [4:0] dp_slot; reg dp_ovf_a; reg [4:0] dp_wr_a;
  always @(posedge clk) if (running && dp_mon) begin
    if (dut.rxu[0].push_s && dut.rxu[0].push_t) begin dp_seen <= 1'b1; dp_slot <= dut.rxu[0].rx_wr; end
    if (dut.rxu[0].push_s && (dut.rxu[0].rx_wr == Pcfg[4:0]) && (cal_firetb < 0)) cal_firetb <= dut.tb;
  end

  task build_dp(input integer pf); begin
    clr_img; spin123;
    img[0]=setc(pf-1);              // prefill pf SAMPLEs
    img[1]=loadw(16'd4);
    img[2]=sample(16'h0001);
    img[3]=brnz(9'd1);
    img[4]=tstamp_rise(16'h0001);   // arm edge capture
    img[5]=loadw(16'd150);          // the coincident SAMPLE (fires well after prefill)
    img[6]=sample(16'h0001);
    img[7]=SPINC; img[8]=brnz(9'd7);
  end endtask

  // room case (pf small): double-push lands SAMPLE@slot, TSTAMP@slot+1, wr+=2
  // full case (pf=15): double-push rejected -> overflow set, wr unchanged
  task phase_dp(input integer pf, input fullcase); begin
    Pcfg = pf;
    // (1) calibrate: no edge, find the tb at which the coincident sample fires
    build_dp(pf); drive_edge = 0; cal_firetb = -1; dp_seen = 0; dp_mon = 1;
    load128; repeat (5000) @(negedge clk);
    running = 0; repeat (4) @(negedge clk);
    if (cal_firetb < 2) begin errors=errors+1; $display("  [DP pf=%0d] CAL FAIL firetb=%0d", pf, cal_firetb); end
    else begin
      // (2) ONE real run at the proven alignment (edge_seen == sample fire). No sweep: a
      // reload would not clear rx_mem, and a stale entry could mask a mis-indexed write.
      // The double-push SAMPLE captures pin0=1 (edge already high) -> data 0x0001, which
      // distinguishes a FRESH write at the expected slot from a stale 0x0000 left behind.
      build_dp(pf); drive_edge = 1; edge_tb = cal_firetb - 3; dp_seen = 0;
      load128; repeat (4000) @(negedge clk);
      dp_ovf_a = ovf0; dp_wr_a = wr0;
      running = 0; repeat (4) @(negedge clk);
      if (!dp_seen) begin errors=errors+1;
        $display("  [DP pf=%0d] FAIL no same-cycle 2'b11 double-push occurred (align edge_tb=%0d)", pf, cal_firetb-3); end
      else if (!fullcase) begin
        $display("  [DP pf=%0d] slot=%0d  mem[slot]=%05h (exp 2_0001)  mem[slot+1].tag=%b (exp10) data=%0d  wr=%0d",
                 pf, dp_slot, dut.rxu[0].rx_mem[dp_slot], dut.rxu[0].rx_mem[dp_slot+1][17:16],
                 dut.rxu[0].rx_mem[dp_slot+1][15:0], dp_wr_a);
        if (dp_slot < 5'd8) begin errors=errors+1; $display("    FAIL double-push slot %0d < 8 (index-wrap not exercised)", dp_slot); end
        if (dut.rxu[0].rx_mem[dp_slot]          !== {2'b01,16'h0001}) begin errors=errors+1; $display("    FAIL fresh SAMPLE not at slot %0d (rx_s index / wr wrong)", dp_slot); end
        if (dut.rxu[0].rx_mem[dp_slot+1][17:16] !== 2'b10) begin errors=errors+1; $display("    FAIL TSTAMP not at slot %0d (rx_wr_nxt wrong)", dp_slot+1); end
        if (dut.rxu[0].rx_mem[dp_slot+1][15:0]  === 16'h0000) begin errors=errors+1; $display("    FAIL TSTAMP at slot %0d has stale/zero timestamp", dp_slot+1); end
        if (dp_wr_a !== (dp_slot + 5'd2)) begin errors=errors+1; $display("    FAIL wr=%0d exp %0d (wr+2 on double-push)", dp_wr_a, dp_slot+2); end
      end else begin
        $display("  [DPFULL pf=%0d] slot=%0d ovf=%b wr=%0d (exp ovf1, wr unchanged=15)", pf, dp_slot, dp_ovf_a, dp_wr_a);
        if (dp_ovf_a !== 1'b1) begin errors=errors+1; $display("    FAIL ovf=%b exp 1 (double-push no room)", dp_ovf_a); end
        if (dp_wr_a !== 5'd15) begin errors=errors+1; $display("    FAIL wr=%0d exp 15 (near-full double-push must NOT write)", dp_wr_a); end
      end
    end
    dp_mon = 0; drive_edge = 0;
  end endtask

  initial begin
    phase_ov;
    phase_pp;
    phase_hi(10, 1'b0);   // TSTAMP push at wr=10  -> index [3:0]
    phase_hi(16, 1'b1);   // TSTAMP push while full -> 2'b01 overflow set
    phase_dp(9,  1'b0);   // double-push with room at slot 9/10
    phase_dp(15, 1'b1);   // double-push near-full -> room check + overflow
    if (errors==0)
      $display("TB_RESULT PASS: RX-FIFO deep coverage -- overflow, RXLD multi-pop, TSTAMP push at high wr + while full, and same-cycle SAMPLE+TSTAMP double-push (slot/pointer/room/overflow) all correct");
    else
      $display("TB_RESULT FAIL: errors=%0d", errors);
    $finish;
  end
endmodule
