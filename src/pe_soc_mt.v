/* pe_soc_mt.v -- A8 hardware-threads SoC (concurrency track). N=4 program contexts,
 * each an instance of the SAME proven `sequencer` with its own small program memory,
 * issuing into the ONE shared `pifo` (appointment queue). A round-robin token grants
 * the issue slot (held 2 cycles so each thread gets a full fetch+execute), each
 * thread's appointment mask is intersected with its DISJOINT pin-ownership mask, and
 * the shared time base fires appointments by time -> so several protocols run at once
 * (C9) and one thread cannot touch another's pins (spatial B4). The single-thread
 * submission top `pe_soc.v` is untouched; this is the concurrency variant.
 *   docs/hardware_threads.md. Temporal no-starvation (per-thread quota) + the E7
 *   self-composition proof are the remaining refinement; ownership masks give the
 *   spatial isolation demonstrated here.
 * SPDX-License-Identifier: Apache-2.0 */
`default_nettype none
module tt_um_barsat_pe_chip_mt (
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

  // disjoint pin-ownership masks (load-time constants here): t0 pin0, t1 pins1-2,
  // t2 pins3-4, t3 pins5-7. Pairwise disjoint by construction.
  function [15:0] own(input [1:0] t);
    case (t)
      2'd0: own = 16'h0001;
      2'd1: own = 16'h0006;
      2'd2: own = 16'h0018;
      default: own = 16'h00E0;
    endcase
  endfunction

  // ---- SPI-slave host loader: 32 words/thread, load_addr[6:5]=thread, [4:0]=word ----
  reg [1:0]  sck_sync;
  reg [31:0] sh;
  reg [5:0]  cnt;
  reg [6:0]  load_addr;
  reg        wr;
  wire       sck_rise = (sck_sync == 2'b01);
  always @(posedge clk) begin
    if (reset) begin sck_sync <= 2'b0; cnt <= 6'b0; load_addr <= 7'b0; wr <= 1'b0; end
    else begin
      sck_sync <= {sck_sync[0], host_sck};
      wr <= 1'b0;
      if (!run && !host_cs && sck_rise) begin
        sh  <= {sh[30:0], host_mosi};
        cnt <= cnt + 6'b1;
        if (cnt == 6'd31) begin wr <= 1'b1; cnt <= 6'b0; end
      end
      if (wr) load_addr <= load_addr + 7'b1;
    end
  end
  wire [1:0] load_thread = load_addr[6:5];
  wire [4:0] load_word   = load_addr[4:0];

  // ---- A6 input synchronizer (shared) ----
  reg [15:0] pin_s1, pin_s2;
  always @(posedge clk) begin
    if (reset) begin pin_s1 <= 16'b0; pin_s2 <= 16'b0; end
    else begin pin_s1 <= {uio_in, ui_in}; pin_s2 <= pin_s1; end
  end

  wire seq_clear = reset | ~run;

  // ---- round-robin issue token: hold each thread 2 cycles (fetch+execute) ----
  reg [2:0] sched;
  always @(posedge clk) begin
    if (seq_clear) sched <= 3'b0; else sched <= sched + 3'b1;
  end
  wire [1:0] cur = sched[2:1];

  // ---- shared PIFO status (declared before sequencers for backpressure binding) ----
  wire        head_valid, any_valid, free_found;
  wire [31:0] head_key;
  wire [15:0] head_mask, head_values;
  wire [1:0]  head_mode, head_kind;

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
    wire thread_ready = (cur == t[1:0]) & free_found;   // this thread's issue grant
    wire [31:0] mem_dout;
    prog_mem #(.AW(5), .WORDS(32)) u_mem (
        .clk(clk),
        .wen((~run) & wr & (load_thread == t[1:0])),
        .ren(run),
        .addr({4'b0, (run ? pc[t][4:0] : load_word)}),
        .din(sh), .dout(mem_dout));
    assign instr[t] = mem_dout;
    sequencer seq_i (
        .clock(clk), .clear(seq_clear), .instr(instr[t]),
        .pin_in(pin_s2), .q_ready(thread_ready), .q_empty(~any_valid),
        .pc(pc[t]), .now(seq_now[t]), .q_write(q_write[t]), .q_delta(),
        .q_pin(q_pin[t]), .q_value(q_value[t]), .q_chain(),
        .q_is_setm(q_is_setm[t]), .q_mask(q_mask[t]), .q_mode(q_mode[t]),
        .q_kind(q_kind[t]), .q_arm(), .q_watch(), .q_edge(),
        .stalled(), .shifter(shifter[t]));
  end endgenerate

  // ---- issue mux: the current (granted) thread's appointment, ownership-masked ----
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
  wire [15:0] ins_mask   = raw_mask & own(cur);                 // confine to owned pins
  wire [15:0] ins_values = c_is_setm ? c_shifter[15:0]
                                     : (c_value[0] ? onehot : 16'b0);
  wire [1:0]  ins_mode   = c_is_setm ? c_mode : ((c_value == 2'b10) ? 2'b10 : 2'b00);
  wire [31:0] ins_key    = (c_kind == 2'b01) ? (c_now + {16'b0, c_shifter[15:0]}) : c_now;

  // ---- shared time base + fire ----
  reg        started;
  reg [31:0] tb;
  wire [31:0] tb_diff = tb - head_key;
  wire        due     = ~tb_diff[31];
  wire        fire    = started & head_valid & due;
  reg        late;
  reg [15:0] pins;
  reg [7:0]  uio_oe_r;

  pifo u_q (
      .clock(clk), .clear(seq_clear),
      .insert(c_write), .ins_key(ins_key),
      .ins_mask(ins_mask), .ins_values(ins_values), .ins_mode(ins_mode), .ins_kind(c_kind),
      .pop(fire), .head_valid(head_valid), .head_key(head_key),
      .head_mask(head_mask), .head_values(head_values), .head_mode(head_mode), .head_kind(head_kind),
      .any_valid(any_valid), .free_found(free_found));

  always @(posedge clk) begin
    if (seq_clear) begin
      started <= 1'b0; tb <= 32'b0; pins <= 16'b0; late <= 1'b0; uio_oe_r <= 8'hFF;
    end else begin
      if (!started && head_valid) begin started <= 1'b1; tb <= 32'b0; end
      else if (started)              tb <= tb + 32'b1;
      if (fire && head_kind == 2'b00) begin    // OUTPUT appointment drives pins
        pins <= (pins & ~head_mask) | (head_values & head_mask);
        if (head_mode == 2'b10) uio_oe_r <= uio_oe_r & ~head_mask[15:8];
        else                    uio_oe_r <= uio_oe_r |  head_mask[15:8];
      end
      if (fire && tb_diff != 32'b0) late <= 1'b1;
    end
  end

  assign uo_out  = pins[7:0];
  assign uio_out = pins[15:8];
  assign uio_oe  = uio_oe_r;
  wire _unused = &{ena, late, head_kind[1],
                   q_pin[0][3:0], pin_s2[15:8], 1'b0};
endmodule
`default_nettype wire
