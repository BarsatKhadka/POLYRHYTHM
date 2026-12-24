/* pe_soc_mt_hs_bigmem.v -- GROWN-MEMORY variant of the zero-jitter head-sort SoC.
 *
 * IDENTICAL to src/pe_soc_mt_hs.v (tt_um_barsat_pe_chip_mt_hs) in every respect
 * EXCEPT the per-thread program memory is grown 32 -> 50 words (AW 5 -> 6), using
 * the die-area headroom of the 6x4 submission (the 32-word mt_hs closes 50 MHz all
 * corners at ~51% floorplan density). This lets a full single-thread protocol
 * program (<=50 words) run on ONE of the four threads -- closing the evidence gap
 * that the four-thread SUBMISSION engine itself runs the protocol set, not just the
 * single-thread pe_soc.v. The SPI loader word-address is widened 5->6 bits and the
 * thread select moves to load_addr[7:6].
 *
 * SIZE CHOICE (hardened, honest): 50 words/thread is the largest that CLOSES at 6x4
 * / 50 MHz. 64 words/thread (AW=6 full) and 58 words/thread both BUST the fixed 6x4
 * die -- detailed-placement legalization fails under timing-repair buffering at the
 * resulting density (0.85 / 0.79 floorplan util). 50 words (0.70 floorplan util)
 * routes 0-DRC and closes all corners, and fits the entire loopback_rtl protocol set
 * (max 50 words) plus the 50-word DShot-6 frame.
 *
 * The original 32-word mt_hs (src/pe_soc_mt_hs.v) is preserved byte-identical.
 *
 * HEAD-SORT + MULTI-APPLY concurrency SoC (ZERO-jitter variant).
 *
 * Same 4-context concurrency architecture as pe_soc_mt.v, but the shared appointment
 * queue is the HEAD-SORT PIFO (eval/headsort/pifo_headsort.v): N per-thread monotone
 * FIFOs + a 4-wide head sort + a 4-wide MULTI-APPLY fire port. Because owned-pin masks
 * are disjoint across threads, every DUE head fires the SAME cycle (union override), so
 * a thread's appointment fires on its EXACT due cycle regardless of the others -- EXACT
 * ZERO jitter (vs the single-port pe_soc_mt.v bounded QF=13-cycle jitter), proven sound
 * in formal/zero_jitter_multiapply_z3.py. The per-thread FIFO depth Q=4 IS the quota: a
 * strict Q-per-thread partition (16 total), so admission is unconditional up to Q and the
 * occ/r_other shared-pool logic of pe_soc_mt is unnecessary.
 *
 * The frozen single-thread submission (src/pe_soc.v, src/pifo.v) and the bounded-jitter
 * src/pe_soc_mt.v are UNTOUCHED; this is a separate variant.
 * SPDX-License-Identifier: Apache-2.0 */
`default_nettype none
module tt_um_barsat_pe_chip_mt_hs_bigmem (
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
      2'd0: own = 16'h0001;
      2'd1: own = 16'h0006;
      2'd2: own = 16'h0018;
      default: own = 16'h00E0;
    endcase
  endfunction

  // ---- SPI-slave host loader: 50 words/thread (grown from 32; AW=6) ----
  reg [1:0]  sck_sync;
  reg [31:0] sh;
  reg [5:0]  cnt;
  reg [7:0]  load_addr;
  reg        wr;
  wire       sck_rise = (sck_sync == 2'b01);
  always @(posedge clk) begin
    if (reset) begin sck_sync <= 2'b0; cnt <= 6'b0; load_addr <= 8'b0; wr <= 1'b0; end
    else begin
      sck_sync <= {sck_sync[0], host_sck};
      wr <= 1'b0;
      if (!run && !host_cs && sck_rise) begin
        sh  <= {sh[30:0], host_mosi};
        cnt <= cnt + 6'b1;
        if (cnt == 6'd31) begin wr <= 1'b1; cnt <= 6'b0; end
      end
      if (wr) load_addr <= load_addr + 8'b1;
    end
  end
  wire [1:0] load_thread = load_addr[7:6];
  wire [5:0] load_word   = load_addr[5:0];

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
  wire [1:0] cur = sched[2:1];

  // ---- head-sort PIFO status ----
  wire           any_due, head_valid;
  wire [N-1:0]   fire_mask_t, admit_full;
  wire [15:0]    fire_mask, fire_values;
  wire [31:0]    head_key;
  wire [1:0]     head_tid;

  // strict per-thread quota = FIFO-not-full for the granted thread (Q reserved each)
  wire admit = ~admit_full[cur];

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

  genvar t;
  generate for (t = 0; t < N; t = t + 1) begin : threads
    wire thread_ready = (cur == t[1:0]) & admit;
    wire [31:0] mem_dout;
    prog_mem #(.AW(6), .WORDS(50)) u_mem (
        .clk(clk),
        .wen((~run) & wr & (load_thread == t[1:0])),
        .ren(run),
        .addr({3'b0, (run ? pc[t][5:0] : load_word)}),
        .din(sh), .dout(mem_dout));
    assign instr[t] = mem_dout;
    sequencer seq_i (
        .clock(clk), .clear(seq_clear), .instr(instr[t]),
        .pin_in(pin_s2), .q_ready(thread_ready), .q_empty(~head_valid),
        .pc(pc[t]), .now(seq_now[t]), .q_write(q_write[t]), .q_delta(),
        .q_pin(q_pin[t]), .q_value(q_value[t]), .q_chain(),
        .q_is_setm(q_is_setm[t]), .q_mask(q_mask[t]), .q_mode(q_mode[t]),
        .q_kind(q_kind[t]), .q_arm(), .q_watch(), .q_edge(),
        .stalled(), .shifter(shifter[t]));
  end endgenerate

  // ---- issue mux: granted thread's appointment, ownership-masked ----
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

  // ---- shared time base ----
  reg        started;
  reg [31:0] tb;
  reg        late;
  reg [15:0] pins;
  reg [7:0]  uio_oe_r;

  pifo_headsort #(.N(N), .Q(4)) u_q (
      .clock(clk), .clear(seq_clear), .run_en(started), .tb(tb),
      .insert(c_write), .ins_tid(cur), .ins_key(ins_key),
      .ins_mask(ins_mask), .ins_values(ins_values), .ins_mode(ins_mode), .ins_kind(c_kind),
      .any_due(any_due), .fire_mask_t(fire_mask_t), .fire_mask(fire_mask), .fire_values(fire_values),
      .head_valid(head_valid), .head_key(head_key), .head_tid(head_tid), .admit_full(admit_full));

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

  assign uo_out  = pins[7:0];
  assign uio_out = pins[15:8];
  assign uio_oe  = uio_oe_r;
  wire _unused = &{ena, late, fire_mask_t, head_tid,
                   q_pin[0][3:0], pin_s2[15:8], c_mode, 1'b0};
endmodule
`default_nettype wire
