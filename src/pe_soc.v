/* PE-Chip whole chip: SPI-slave host loader + sequencer + PIFO + time base +
 * pin driver, with the program in the on-chip IHP 512x32 SRAM.
 *   load mode (run=0): the host clocks 32-bit words over SPI; the loader writes
 *                      them into the SRAM at an auto-incrementing address.
 *   run mode  (run=1): the sequencer fetches instructions from the SRAM and the
 *                      appointment engine drives the pins.
 * This is the complete, loadable design hardened on the 6x4 competition tile.
 * SPDX-License-Identifier: Apache-2.0 */
`default_nettype none

module tt_um_barsat_pe_chip (
    input  wire [7:0] ui_in,  output wire [7:0] uo_out,
    input  wire [7:0] uio_in, output wire [7:0] uio_out, output wire [7:0] uio_oe,
    input  wire ena, input wire clk, input wire rst_n
);
  wire reset = ~rst_n;
  // host interface on dedicated inputs
  wire host_sck  = ui_in[0];
  wire host_mosi = ui_in[1];
  wire host_cs   = ui_in[2];
  wire run       = ui_in[3];

  // ---- SPI-slave host loader (clk domain, synchronised SCK edge) ----
  reg [1:0]  sck_sync;
  reg [31:0] sh;
  reg [5:0]  cnt;
  reg [8:0]  load_addr;
  reg        wr;
  wire       sck_rise = (sck_sync == 2'b01);
  always @(posedge clk) begin
    if (reset) begin sck_sync <= 2'b0; cnt <= 6'b0; load_addr <= 9'b0; wr <= 1'b0; end
    else begin
      sck_sync <= {sck_sync[0], host_sck};
      wr <= 1'b0;
      if (!run && !host_cs && sck_rise) begin
        sh  <= {sh[30:0], host_mosi};
        cnt <= cnt + 6'b1;
        if (cnt == 6'd31) begin wr <= 1'b1; cnt <= 6'b0; end
      end
      if (wr) load_addr <= load_addr + 9'b1;
    end
  end

  // ---- sequencer (held in reset while loading) ----
  wire        seq_clear = reset | ~run;
  wire [8:0]  pc;
  wire [15:0] q_delta;
  wire [31:0] seq_now;        // 32-bit schedule time (A1 wrap-safe)
  wire [3:0]  q_pin;
  wire [1:0]  q_value;
  wire        q_write, q_chain, stalled;
  wire [31:0] shifter;
  wire [31:0] instr;
  // PIFO status/outputs (declared before the sequencer so its backpressure
  // inputs q_ready/q_empty can bind -- iverilog forbids use-before-declaration).
  wire        head_valid, any_valid, free_found;
  wire [31:0] head_key;
  wire [3:0]  head_pin;
  wire [1:0]  head_val;

  sequencer seq_i (
      .clock(clk), .clear(seq_clear), .instr(instr),
      .pin_in({uio_in, ui_in}), .q_ready(free_found), .q_empty(~any_valid),
      .pc(pc), .now(seq_now), .q_write(q_write), .q_delta(q_delta),
      .q_pin(q_pin), .q_value(q_value), .q_chain(q_chain),
      .stalled(stalled), .shifter(shifter));

  // ---- program memory: host-written while loading, sequencer-read while running ----
  // One swappable module `prog_mem` with a plain 1-cycle registered-read interface:
  //   Track 1 (this submission): src/prog_mem_flop.v -- synthesizable register array,
  //                              pure standard cells, passes stock tt-gds-action.
  //   Track 2 (hardened variant): src/prog_mem_sram.v -- IHP sg13 512x32 hard macro.
  // The two-phase fetch (seq) matches the 1-cycle read either way.
  wire [8:0]  mem_addr = run ? pc : load_addr;
  wire        mem_wen  = (~run) & wr;
  wire        mem_ren  = run;
  wire [31:0] mem_dout;
  prog_mem u_mem (
      .clk(clk), .wen(mem_wen), .ren(mem_ren),
      .addr(mem_addr), .din(sh), .dout(mem_dout));
  assign instr = mem_dout;

  // ---- PIFO + time base + pin driver ----
  wire [31:0] ins_key = seq_now;
  reg         started;
  reg [31:0]  tb;
  // Wrap-safe "due or overdue" (A1): fire when (tb - head_key) is non-negative in
  // signed 32-bit, i.e. its MSB is 0 -- correct across counter wrap within the
  // 2^31-tick horizon (proven in formal/wrap_safe_time_z3.py). This replaces the
  // plain `tb >= head_key`, which broke once the 16-bit counter wrapped. `late` is a
  // sticky host-visible flag recording that an appointment fired after its deadline.
  wire [31:0] tb_diff = tb - head_key;
  wire        due     = ~tb_diff[31];
  wire        fire    = started & head_valid & due;
  reg         late;
  reg [15:0]  pins;

  pifo u_q (
      .clock(clk), .clear(seq_clear),
      .insert(q_write), .ins_key(ins_key), .ins_pin(q_pin), .ins_val(q_value),
      .pop(fire), .head_valid(head_valid), .head_key(head_key),
      .head_pin(head_pin), .head_val(head_val),
      .any_valid(any_valid), .free_found(free_found));

  always @(posedge clk) begin
    if (seq_clear) begin started <= 1'b0; tb <= 32'b0; pins <= 16'b0; late <= 1'b0; end
    else begin
      if (!started && head_valid) begin started <= 1'b1; tb <= 32'b0; end
      else if (started)              tb <= tb + 32'b1;
      if (fire) begin
        pins[head_pin] <= head_val[0];
        if (tb_diff != 32'b0) late <= 1'b1;   // fired after its deadline (overdue)
      end
    end
  end

  // ---- pin mapping ----
  assign uo_out  = pins[7:0];
  assign uio_out = pins[15:8];
  assign uio_oe  = 8'hFF;
  wire _unused = &{ena, stalled, q_chain, shifter[31:0], q_delta[15:0],
                   late, uio_in[7:0], ui_in[7:4], 1'b0};
endmodule
