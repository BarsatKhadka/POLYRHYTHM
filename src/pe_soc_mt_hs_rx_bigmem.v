/* pe_soc_mt_hs_rx.v -- HEAD-SORT + MULTI-APPLY zero-jitter SoC with INDEPENDENT
 * per-thread ASYNCHRONOUS RECEIVE + REACTIVE execution.
 *
 * This is a COPY of src/pe_soc_mt_hs.v (the shipped four-thread zero-jitter head-sort
 * SoC) extended so that EACH of the 4 threads can RECEIVE on its OWN input pins and
 * react concurrently -- not just emit. The emit / multi-apply / head-sort / zero-jitter
 * FIRE path is preserved BYTE-FOR-BYTE from mt_hs (the pifo fabric, the time base, the
 * multi-apply `pins`/`uio_oe_r` update). The additions are:
 *
 *   (A) Per-thread edge-capture unit (A3 TSTAMP), replicated from src/pe_soc.v, driven
 *       by that thread's q_arm/q_watch/q_edge; the watched pin + its level are MASKED to
 *       the thread's ownership own(t) so a thread only times edges on ITS OWN pins.
 *   (B) Per-thread 16-entry RX FIFO (A3/A4), replicated from src/pe_soc.v: pushes a
 *       SAMPLE word {01, pin_in & head_mask} when that thread's SAMPLE head fires, and a
 *       TSTAMP word {10, tb[15:0]} when that thread sees its watched edge. Captured pins
 *       are MASKED to own(t) (disjoint per thread). The FIFO head data feeds back into
 *       the sequencer (rx_data) and RXLD pops it (rx_pop_req) -- the receive->datapath
 *       reactive loop, per thread and concurrent.
 *   (C) The round-robin arbiter SKIPS a WAITPIN-stalled thread's issue slot (grants the
 *       next non-WAITPIN thread) so a thread parked on WAITPIN does not waste issue
 *       bandwidth. Kept deadlock-free: WAITPIN progress depends on pin_in, not on the
 *       grant, so skipping never starves it; if ALL four are on WAITPIN the arbiter
 *       simply idles. When no thread is on WAITPIN the arbiter is BIT-IDENTICAL to mt_hs
 *       (cur == sched[2:1]), so the zero-jitter cover TB behaves exactly as before.
 *
 * src/pe_soc_mt_hs.v (shipped), src/pe_soc.v, src/pifo.v, src/sequencer.v are UNTOUCHED;
 * this is an additive prototype variant using src/pifo_headsort_rx.v.
 * SPDX-License-Identifier: Apache-2.0 */
`default_nettype none
// BIGMEM transceiver variant: thread 0 carries a 512x32 SRAM program memory (vs the
// 32-word flop slot of the shipped _rx top) so a WIDE firmware -- e.g. the 213-word USB
// low-speed packet -- fits a single thread. Threads 1-3 keep their 32-word flop slots.
// Thread 0 owns pins 0,1 (USB D+/D-); the other threads' ownership stays disjoint. The
// 4 RX units, CRC verb, head-sort multi-apply and zero-jitter fire path are preserved.
module tt_um_barsat_pe_chip_mt_hs_rx_bm (
    input  wire [7:0] ui_in,  output wire [7:0] uo_out,
    input  wire [7:0] uio_in, output wire [7:0] uio_out, output wire [7:0] uio_oe,
    input  wire ena, input wire clk, input wire rst_n
);
  localparam N = 4;
  wire reset = ~rst_n;
  wire host_sck  = ui_in[0];
  wire host_mosi = ui_in[1];
  wire host_cs   = ui_in[2];
  wire run       = ui_in[3];

  function [15:0] own(input [1:0] t);
    case (t)
      2'd0: own = 16'h0003;   // pins 0,1  (USB D+/D-; thread 0 drives both lines)
      2'd1: own = 16'h0004;   // pin 2
      2'd2: own = 16'h0018;   // pins 3,4
      default: own = 16'h00E0; // pins 5,6,7
    endcase
  endfunction

  // ---- SPI-slave host loader -------------------------------------------------------
  // Address map (linear write counter):
  //   0 .. 255  -> thread 0 SRAM (256 words, holds USB's 213-word packet), word=load_addr[7:0]
  //   256..287  -> thread 1 flop (32 words),  word = load_addr[4:0]
  //   288..319  -> thread 2 flop
  //   320..351  -> thread 3 flop
  // load_addr[8] selects the thread-0 region (low) vs the flop-thread region (high);
  // within the high region load_addr[6:5] in {0,1,2} picks thread {1,2,3}.
  reg [1:0]  sck_sync;
  reg [31:0] sh;
  reg [5:0]  cnt;
  reg [9:0]  load_addr;
  reg        wr;
  wire       sck_rise = (sck_sync == 2'b01);
  always @(posedge clk) begin
    if (reset) begin sck_sync <= 2'b0; cnt <= 6'b0; load_addr <= 10'b0; wr <= 1'b0; end
    else begin
      sck_sync <= {sck_sync[0], host_sck};
      wr <= 1'b0;
      if (!run && !host_cs && sck_rise) begin
        sh  <= {sh[30:0], host_mosi};
        cnt <= cnt + 6'b1;
        if (cnt == 6'd31) begin wr <= 1'b1; cnt <= 6'b0; end
      end
      if (wr) load_addr <= load_addr + 10'b1;
    end
  end
  wire       ld_t0      = ~load_addr[8];        // thread-0 SRAM region (0..255)
  wire [7:0] load_word8 = load_addr[7:0];       // thread-0 SRAM write address
  wire [1:0] load_hi    = load_addr[6:5];       // high region -> thread {1,2,3}
  wire [4:0] load_word  = load_addr[4:0];       // flop-thread word

  // ---- A6 input synchronizer ----
  reg [15:0] pin_s1, pin_s2;
  always @(posedge clk) begin
    if (reset) begin pin_s1 <= 16'b0; pin_s2 <= 16'b0; end
    else begin pin_s1 <= {uio_in, ui_in}; pin_s2 <= pin_s1; end
  end

  wire seq_clear = reset | ~run;

  // ---- round-robin issue token: hold each thread 2 cycles ----
  reg [2:0] sched;
  always @(posedge clk) begin
    if (seq_clear) sched <= 3'b0; else sched <= sched + 3'b1;
  end
  wire [1:0] cur0 = sched[2:1];     // base round-robin pointer (== mt_hs `cur`)

  // ---- head-sort PIFO status ----
  wire           any_due, head_valid;
  wire [N-1:0]   fire_mask_t, admit_full;
  wire [15:0]    fire_mask, fire_values;
  wire [31:0]    head_key;
  wire [1:0]     head_tid;
  wire [2*N-1:0] head_kind_flat;    // per-thread head kind (RX capture)
  wire [16*N-1:0] head_mask_flat;   // per-thread head mask (RX capture)
  wire [N-1:0]    thread_empty;     // per-thread FIFO empty -> per-thread WAITPIN sync

  // ---- N sequencer contexts + per-thread memories ----
  wire [8:0]  pc        [0:N-1];
  wire [31:0] seq_now   [0:N-1];
  wire [31:0] shifter   [0:N-1];
  wire        q_write   [0:N-1];
  wire [3:0]  q_pin     [0:N-1];
  wire [1:0]  q_value   [0:N-1];
  wire        q_is_setm [0:N-1];
  wire [15:0] q_mask    [0:N-1];
  wire [1:0]  q_mode    [0:N-1];
  wire [1:0]  q_kind    [0:N-1];
  wire [31:0] instr     [0:N-1];
  // per-thread receive/reactive wiring (connected -- the mt_hs gap filled)
  wire        q_arm_w   [0:N-1];
  wire [15:0] q_watch_w [0:N-1];
  wire        q_edge_w  [0:N-1];
  wire [15:0] rx_data_w [0:N-1];    // RX FIFO head data -> sequencer accumulator (RXLD)
  wire        rx_pop_w  [0:N-1];    // sequencer RXLD pop request -> RX FIFO
  wire        stalled_w [0:N-1];    // WAITPIN/backpressure stall (observability)

  // ---- (C) WAITPIN-skip arbiter -------------------------------------------------
  // A thread parked on a WAITPIN (opcode 6) cannot issue an appointment and its PC
  // advance depends on pin_in (NOT on the grant), so granting it the issue slot wastes
  // bandwidth. We decode "is on WAITPIN" straight from the fetched opcode and let the
  // arbiter grant the next non-WAITPIN thread instead. We deliberately do NOT skip on
  // the sequencer `stalled` output, because `stalled` is also asserted by simple
  // backpressure (~q_ready) for a thread that merely isn't granted yet -- skipping on
  // that would starve exactly the threads we want to serve. Decoding WAITPIN is the
  // only safe, deadlock-free skip: if all four are on WAITPIN we just idle (they each
  // resume on their own pin independently of any grant).
  wire [N-1:0] is_waitpin;
  wire [1:0]   c1 = cur0 + 2'd1;
  wire [1:0]   c2 = cur0 + 2'd2;
  wire [1:0]   c3 = cur0 + 2'd3;
  reg  [1:0]   cur;        // effective granted thread (== cur0 when nobody is on WAITPIN)
  reg          grant_ok;   // 0 only when ALL threads are on WAITPIN (arbiter idles)
  always @* begin
    grant_ok = 1'b1;
    if      (!is_waitpin[cur0]) cur = cur0;
    else if (!is_waitpin[c1])   cur = c1;
    else if (!is_waitpin[c2])   cur = c2;
    else if (!is_waitpin[c3])   cur = c3;
    else begin cur = cur0; grant_ok = 1'b0; end   // all on WAITPIN -> idle (deadlock-free)
  end
  // strict per-thread quota = FIFO-not-full for the granted thread (Q reserved each)
  wire admit = grant_ok & ~admit_full[cur];

  genvar t;
  generate for (t = 0; t < N; t = t + 1) begin : threads
    wire thread_ready = (cur == t[1:0]) & admit;
    wire [31:0] mem_dout;
    if (t == 0) begin : mem_sram
      // thread 0: 256x32 single-port SRAM hard macro (1-cycle registered read, same fetch
      // timing the flop memory presents, so the sequencer's two-phase fetch is unchanged).
      // 256 words holds the USB low-speed packet (213 words); right-sized vs the 512 macro
      // to shrink the footprint (416x119 vs 416x191 um) and the SRAM->decode wire delay.
      RM_IHPSG13_1P_256x32_c2_bm_bist u_mem (
          .A_CLK(clk), .A_MEN(1'b1),
          .A_WEN((~run) & wr & ld_t0),
          .A_REN(run),
          .A_ADDR(run ? pc[0][7:0] : load_word8),
          .A_DIN(sh), .A_DLY(1'b1), .A_DOUT(mem_dout),
          .A_BM(32'hFFFF_FFFF),
          .A_BIST_CLK(1'b0), .A_BIST_EN(1'b0), .A_BIST_MEN(1'b0), .A_BIST_WEN(1'b0),
          .A_BIST_REN(1'b0), .A_BIST_ADDR(8'd0), .A_BIST_DIN(32'd0), .A_BIST_BM(32'd0));
    end else begin : mem_flop
      prog_mem #(.AW(5), .WORDS(32)) u_mem (
          .clk(clk),
          .wen((~run) & wr & load_addr[8] & (load_hi == (t-1))),
          .ren(run),
          .addr({4'b0, (run ? pc[t][4:0] : load_word)}),
          .din(sh), .dout(mem_dout));
    end
    // Instruction pipeline register: splits the memory read-data -> decode path into two
    // cycles (mem clock-to-Q -> instr_q, then instr_q -> decode). With the 3-phase fetch
    // sequencer this takes the SRAM macro's slow-corner clock-to-Q out of the decode
    // critical path (fixes slow-corner setup); emitted timing is unchanged (the time base,
    // not the fetch rate, governs edge timing).
    reg [31:0] instr_q;
    always @(posedge clk) if (reset) instr_q <= 32'b0; else instr_q <= mem_dout;
    assign instr[t] = instr_q;
    assign is_waitpin[t] = (instr[t][31:28] == 4'd6);   // WAITPIN opcode (arbiter skip)
    sequencer seq_i (
        .clock(clk), .clear(seq_clear), .instr(instr[t]),
        .pin_in(pin_s2 & own(t[1:0])), .q_ready(thread_ready), .q_empty(thread_empty[t]),  // per-thread WAITPIN sync (decoupled from the global queue)
        .pc(pc[t]), .now(seq_now[t]), .q_write(q_write[t]), .q_delta(),
        .q_pin(q_pin[t]), .q_value(q_value[t]), .q_chain(),
        .q_is_setm(q_is_setm[t]), .q_mask(q_mask[t]), .q_mode(q_mode[t]),
        .q_kind(q_kind[t]), .q_arm(q_arm_w[t]), .q_watch(q_watch_w[t]), .q_edge(q_edge_w[t]),
        .rx_data(rx_data_w[t]), .rx_pop_req(rx_pop_w[t]),
        .stalled(stalled_w[t]), .shifter(shifter[t]));
  end endgenerate

  // ---- issue mux: granted thread's appointment, ownership-masked ---- (IDENTICAL to mt_hs)
  wire        c_write   = q_write[cur];
  wire [3:0]  c_pin     = q_pin[cur];
  wire [1:0]  c_value   = q_value[cur];
  wire        c_is_setm = q_is_setm[cur];
  wire [15:0] c_mask    = q_mask[cur];
  wire [1:0]  c_mode    = q_mode[cur];
  wire [1:0]  c_kind    = q_kind[cur];
  wire [31:0] c_shifter = shifter[cur];
  wire [31:0] c_now     = seq_now[cur];

  wire [15:0] onehot     = 16'b1 << c_pin;
  wire [15:0] raw_mask   = c_is_setm ? c_mask : onehot;
  wire [15:0] ins_mask   = raw_mask & own(cur);
  wire [15:0] ins_values = c_is_setm ? c_shifter[15:0]
                                     : (c_value[0] ? onehot : 16'b0);
  wire [1:0]  ins_mode   = c_is_setm ? c_mode : ((c_value == 2'b10) ? 2'b10 : 2'b00);
  wire [31:0] ins_key    = (c_kind == 2'b01) ? (c_now + {16'b0, c_shifter[15:0]}) : c_now;

  // ---- shared time base ---- (IDENTICAL to mt_hs)
  reg        started;
  reg [31:0] tb;
  reg        late;
  reg [15:0] pins;
  reg [7:0]  uio_oe_r;

  pifo_headsort_rx #(.N(N), .Q(4)) u_q (
      .clock(clk), .clear(seq_clear), .run_en(started), .tb(tb),
      .insert(c_write), .ins_tid(cur), .ins_key(ins_key),
      .ins_mask(ins_mask), .ins_values(ins_values), .ins_mode(ins_mode), .ins_kind(c_kind),
      .any_due(any_due), .fire_mask_t(fire_mask_t), .fire_mask(fire_mask), .fire_values(fire_values),
      .head_valid(head_valid), .head_key(head_key), .head_tid(head_tid), .admit_full(admit_full),
      .head_kind_flat(head_kind_flat), .head_mask_flat(head_mask_flat), .thread_empty(thread_empty));

  // overdue detection (A2 violation / produced-late): earliest head strictly before tb
  wire [31:0] tb_diff = tb - head_key;
  wire        overdue = started & head_valid & (tb_diff != 32'b0) & ~tb_diff[31];

  always @(posedge clk) begin
    if (seq_clear) begin
      started <= 1'b0; tb <= 32'b0; pins <= 16'b0; late <= 1'b0; uio_oe_r <= 8'hFF;
    end else begin
      if (!started && head_valid) begin started <= 1'b1; tb <= 32'b0; end
      else if (started)              tb <= tb + 32'b1;
      // MULTI-APPLY: union of all due OUTPUT heads applied in ONE cycle (zero jitter)
      if (started && any_due) begin
        pins     <= (pins & ~fire_mask) | (fire_values & fire_mask);
        uio_oe_r <= uio_oe_r | fire_mask[15:8];   // enable outputs for driven pins
      end
      if (overdue) late <= 1'b1;
    end
  end

  // ================================================================================
  // PER-THREAD ASYNC RECEIVE: edge-capture (TSTAMP) + 16-entry RX FIFO, one per thread.
  // Replicated from src/pe_soc.v (lines ~212-296) and confined to own(t). Each unit is
  // independent -- it reads only its thread's owned input pins and its thread's fire
  // signal, so thread-t capture cannot be perturbed by any other thread's input.
  // ================================================================================
  function [3:0] oh2idx(input [15:0] oh);
    integer kk; begin oh2idx = 4'd0;
      for (kk = 15; kk >= 0; kk = kk - 1) if (oh[kk]) oh2idx = kk[3:0];
    end
  endfunction

  localparam RXN = 16;
  genvar r;
  generate for (r = 0; r < N; r = r + 1) begin : rxu
    // thread r's owned (masked) view of the synchronized pins -- the ONLY pins it sees
    wire [15:0] pin_own = pin_s2 & own(r[1:0]);

    // ---- (A) edge-capture unit (TSTAMP) ----
    reg       armed;
    reg [3:0] watch_idx;
    reg       edge_sel;      // 1 = rising
    reg       prev_lvl;
    wire [15:0] watch_oh = q_watch_w[r] & own(r[1:0]);   // confine the watched pin to own()
    wire      cur_lvl   = pin_own[watch_idx];
    wire      edge_seen = armed & (edge_sel ? (cur_lvl & ~prev_lvl)
                                            : (~cur_lvl & prev_lvl));
    always @(posedge clk) begin
      if (seq_clear) begin armed <= 1'b0; watch_idx <= 4'b0; edge_sel <= 1'b0; prev_lvl <= 1'b0; end
      else begin
        if (q_arm_w[r]) begin
          armed <= 1'b1; edge_sel <= q_edge_w[r];
          watch_idx <= oh2idx(watch_oh);
          prev_lvl  <= pin_own[oh2idx(watch_oh)];        // seed prev with the current level
        end else if (edge_seen) begin
          armed <= 1'b0;                                 // fire once, then disarm
        end
        if (armed) prev_lvl <= cur_lvl;
      end
    end

    // ---- (B) RX FIFO: 16 x {tag[1:0], data[15:0]} ----
    //   tag 01 = SAMPLE (data = pin_own & head_mask), 10 = TSTAMP (data = tb[15:0]).
    reg  [17:0] rx_mem [0:RXN-1];
    reg  [4:0]  rx_wr, rx_rd;
    reg         rx_overflow;
    wire [4:0]  rx_count = rx_wr - rx_rd;              // TB-observable occupancy
    wire        rx_full  = (rx_count >= RXN);
    // this thread's head kind/mask (from the RX fabric tap)
    wire [1:0]  h_kind   = head_kind_flat[2*r +: 2];
    wire [15:0] h_mask   = head_mask_flat[16*r +: 16];
    // SAMPLE push: thread r fired this cycle AND its head is a SAMPLE appointment
    wire        push_s = fire_mask_t[r] & (h_kind == 2'b01);
    wire [17:0] rx_s   = {2'b01, (pin_own & h_mask)};  // captured owned pins
    // TSTAMP push: this thread saw its watched edge
    wire        push_t = edge_seen;
    wire [17:0] rx_t   = {2'b10, tb[15:0]};
    wire [17:0] rx_head = rx_mem[rx_rd[3:0]];
    wire [3:0]  rx_wr_nxt = rx_wr[3:0] + 4'd1;         // 2nd slot for a same-cycle double push
    assign rx_data_w[r] = rx_head[15:0];               // RXLD: feed RX head back to sequencer
    wire        seq_rx_pop = rx_pop_w[r];              // RXLD pop request from this sequencer
    always @(posedge clk) begin
      if (seq_clear) begin rx_wr <= 5'b0; rx_rd <= 5'b0; rx_overflow <= 1'b0; end
      else begin
        case ({push_s, push_t})
          2'b10: if (!rx_full) begin rx_mem[rx_wr[3:0]] <= rx_s; rx_wr <= rx_wr + 5'd1; end
                 else rx_overflow <= 1'b1;
          2'b01: if (!rx_full) begin rx_mem[rx_wr[3:0]] <= rx_t; rx_wr <= rx_wr + 5'd1; end
                 else rx_overflow <= 1'b1;
          2'b11: if (rx_count <= RXN - 2) begin        // room for both
                   rx_mem[rx_wr[3:0]]  <= rx_s;        // sample first (it fired this edge)
                   rx_mem[rx_wr_nxt]   <= rx_t;
                   rx_wr <= rx_wr + 5'd2;
                 end else rx_overflow <= 1'b1;
          default: ;
        endcase
        if (seq_rx_pop & (rx_count != 5'b0)) rx_rd <= rx_rd + 5'd1;  // RXLD pop
      end
    end
  end endgenerate

  assign uo_out  = pins[7:0];
  assign uio_out = pins[15:8];
  assign uio_oe  = uio_oe_r;
  wire _unused = &{ena, late, fire_mask_t, head_tid,
                   q_pin[0][3:0], pin_s2[15:8], c_mode,
                   stalled_w[0], stalled_w[1], stalled_w[2], stalled_w[3],
                   q_value[0][1], 1'b0};
endmodule
`default_nettype wire
