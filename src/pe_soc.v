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
  wire        q_is_setm;       // A2: this appointment is an atomic masked write
  wire [15:0] q_mask;          // A2: masked-pin set (SETM)
  wire [1:0]  q_mode;          // A2: drive mode 00 DRIVE / 10 HIZ
  wire [1:0]  q_kind;          // A3: 00 OUTPUT / 01 SAMPLE
  wire        q_arm, q_edge;   // A3: arm the edge-capture unit (TSTAMP), edge select
  wire [15:0] q_watch;         // A3: one-hot watched pin for TSTAMP
  wire [31:0] shifter;
  wire [31:0] instr;
  // PIFO status/outputs (declared before the sequencer so its backpressure
  // inputs q_ready/q_empty can bind -- iverilog forbids use-before-declaration).
  wire        head_valid, any_valid, free_found;
  wire [31:0] head_key;
  wire [15:0] head_mask;       // A2: widened appointment payload
  wire [15:0] head_values;
  wire [1:0]  head_mode;
  wire [1:0]  head_kind;       // A3: OUTPUT vs SAMPLE at the head
  wire [15:0] rx_data_to_seq;  // RXLD: RX FIFO head fed back into the accumulator
  wire        seq_rx_pop;      // RXLD: sequencer popped the RX FIFO this cycle

  // A6 two-flop input synchronizer on the protocol pins {uio_in, ui_in}. The
  // sequencer (WAITPIN/BRPIN) and the A3 sample/edge-capture all read the
  // synchronized value, so a metastable input cannot corrupt a decision; the
  // 2-cycle latency is the documented input constant.
  reg [15:0] pin_s1, pin_s2;
  always @(posedge clk) begin
    if (reset) begin pin_s1 <= 16'b0; pin_s2 <= 16'b0; end
    else begin pin_s1 <= {uio_in, ui_in}; pin_s2 <= pin_s1; end
  end

  sequencer seq_i (
      .clock(clk), .clear(seq_clear), .instr(instr),
      .pin_in(pin_s2), .q_ready(free_found), .q_empty(~any_valid),
      .pc(pc), .now(seq_now), .q_write(q_write), .q_delta(q_delta),
      .q_pin(q_pin), .q_value(q_value), .q_chain(q_chain),
      .q_is_setm(q_is_setm), .q_mask(q_mask), .q_mode(q_mode),
      .q_kind(q_kind), .q_arm(q_arm), .q_watch(q_watch), .q_edge(q_edge),
      .rx_data(rx_data_to_seq), .rx_pop_req(seq_rx_pop),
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

  // ---- H1: running program-memory checksum (XOR fold of every loaded word) ----
  // Accumulated as the host writes each 32-bit word into the program memory during
  // load (run=0). After load the host reads it back (A4 serial-read mode with
  // source-select ui_in[6]=1) and compares it to the checksum it computed locally,
  // so a corrupted load is caught before run. Reset clears it; a reload (the host
  // drops rst_n to rezero load_addr) therefore also rezeros the checksum so the new
  // program's checksum starts fresh.
  reg [31:0] prog_xor;
  always @(posedge clk) begin
    if (reset)        prog_xor <= 32'b0;
    else if (mem_wen) prog_xor <= prog_xor ^ sh;   // one XOR per accepted word
  end
  wire [15:0] csum16 = prog_xor[15:0] ^ prog_xor[31:16];  // 16-bit folded checksum

  // ---- PIFO + time base + pin driver ----
  // A3: a SAMPLE appointment fires in the FUTURE (seq_now + staged delay); OUTPUT
  // fires at the current cursor like today. The sequencer advances `now` by the
  // delay in both the SAMPLE case and here the key is offset to match.
  wire [31:0] ins_key = (q_kind == 2'b01) ? (seq_now + {16'b0, shifter[15:0]}) : seq_now;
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
  // Distributed output-compare (slow-corner timing redesign): the 16 output pins are driven
  // by per-pin out_compare_unit instances (instantiated below), NOT a central masked write.
  // Each unit is LOADED (ahead) with (fire_time,value,drive) the cycle its OUTPUT appointment
  // reaches the PIFO head, and fires LOCALLY on a wrap-safe tb>=ft compare from its REGISTERED
  // fire-time -- so nothing crosses the die at the fire instant (that cross-die broadcast was
  // the slow-corner limit). The POP stays central (`fire`, below), so queue occupancy /
  // backpressure / the late flag are bit-identical to the central design. The unit fires AND
  // accepts a new load in the same cycle (1-deep), so a stream of same-pin appointments
  // serialized through the single queue head is never dropped (last-writer-wins preserved).
  wire [15:0] pins;            // = u_pin   (per-pin output-compare value)
  wire [7:0]  uio_oe_r;        // = u_oe[15:8] (uio output-enable; SETM HIZ releases bits)
  wire [15:0] u_pin, u_oe;     // driven by the generate-instantiated units below
  assign pins     = u_pin;
  assign uio_oe_r = u_oe[15:8];
  reg         contention;      // A11: sticky read-while-drive mismatch flag
  // Open-drain arbitration loss: on a driven uio pin we INTEND HIGH (sent a '1' =
  // released) but READ LOW -- another node pulled the shared line low (a dominant
  // '0'), so we lost arbitration (I2C multi-controller, CAN) or the bus is shorted.
  wire [7:0]  uio_mismatch = uio_oe_r & pins[15:8] & ~pin_s2[15:8];
  // A13 telemetry: appointment-queue occupancy + its high-water mark.
  reg  [4:0]  q_occ, q_hiwater;
  wire        ins_ok = q_write & free_found;   // an insert the PIFO accepts this cycle
  wire [4:0]  q_occ_next = q_occ + {4'b0, ins_ok} - {4'b0, fire};

  // A2 legacy->wide expansion at insert: a plain SET/SHIFT is the mask special
  // case (one-hot pin); SETM carries its own mask + staged accumulator values +
  // mode. This keeps a single wide payload in the PIFO and one fire path.
  wire [15:0] onehot     = 16'b1 << q_pin;
  wire [15:0] ins_mask   = q_is_setm ? q_mask : onehot;
  wire [15:0] ins_values = q_is_setm ? shifter[15:0]
                                     : (q_value[0] ? onehot : 16'b0);   // High=1 else Low=0
  wire [1:0]  ins_mode   = q_is_setm ? q_mode
                                     : ((q_value == 2'b10) ? 2'b10 : 2'b00); // SET HiZ -> release

  pifo u_q (
      .clock(clk), .clear(seq_clear),
      .insert(q_write), .ins_key(ins_key),
      .ins_mask(ins_mask), .ins_values(ins_values), .ins_mode(ins_mode),
      .ins_kind(q_kind),
      .pop(fire), .head_valid(head_valid), .head_key(head_key),
      .head_mask(head_mask), .head_values(head_values), .head_mode(head_mode),
      .head_kind(head_kind),
      .any_valid(any_valid), .free_found(free_found));

  // --- Distributed output-compare load path. Load the target units when an OUTPUT
  //     appointment ARRIVES at the head (a sparse pulse, then held), so the
  //     (fire_time,value) broadcast to the pad-ring units is OFF the fire-instant critical
  //     path -- a "patient"/multicycle load (GALS/latency-insensitive). The unit then fires
  //     locally from its REGISTERED fire-time, with no broadcast when the edge lands.
  reg         hv_d;
  reg [31:0]  hk_d;
  reg [15:0]  hmask_d, hvals_d;
  reg [1:0]   hmode_d;
  always @(posedge clk) begin
    if (seq_clear) begin
      hv_d <= 1'b0; hk_d <= 32'b0; hmask_d <= 16'b0; hvals_d <= 16'b0; hmode_d <= 2'b0;
    end else begin
      hv_d <= head_valid; hk_d <= head_key; hmask_d <= head_mask;
      hvals_d <= head_values; hmode_d <= head_mode;
    end
  end
  // A NEW OUTPUT head this cycle (identity changed vs last cycle) -> pulse the load. An
  // identical back-to-back payload makes the reload idempotent, so comparing
  // (key,mask,values,mode) is sufficient; the per-pin mask bit re-arms only targeted units.
  wire head_is_out = head_valid & (head_kind == 2'b00);
  wire head_new    = head_is_out & (~hv_d | hk_d != head_key | hmask_d != head_mask
                                    | hvals_d != head_values | hmode_d != head_mode);
  wire load_drive  = (head_mode != 2'b10);   // DRIVE=1, HIZ(2'b10)=release=0
  // Per-pin output-compare unit, inlined (functionally identical to the standalone, tb-
  // validated rtl/out_compare_unit.v -- inlined so pe_soc.v stays a single source file, no
  // build/source-list change). Each pin holds its own pending (fire_time,value,drive) in
  // REGISTERS; the due compare is LOCAL (tb - its own ft), so no cross-die signal crosses at
  // the fire instant. Firing and an arriving load COEXIST (1-deep): a stream of same-pin
  // appointments serialized through the single queue head is never dropped (last-wins kept).
  genvar gi;
  generate for (gi = 0; gi < 16; gi = gi + 1) begin : ocu
    reg         armed, pin_q, oe_q, valr, driver;
    reg [31:0]  ftr;
    reg [31:0]  tb_local;                    // LOCAL, replicated time base (epsilon=0): a
                                             // free-running copy that increments under the same
                                             // clock/reset/start as the central `tb`, so it is
                                             // bit-identical -- and the ONLY wide signal that
                                             // would otherwise cross the die (tb -> 16 compares)
                                             // never has to: each unit counts for itself. Only
                                             // `started`/`seq_clear` (1-bit) reach the units.
    wire [31:0] d   = tb_local - ftr;        // LOCAL wrap-safe compare (A1), per pin
    wire        due = ~d[31];
    wire        ld  = head_new & head_mask[gi];
    always @(posedge clk) begin
      if (seq_clear) begin
        armed <= 1'b0; pin_q <= 1'b0; oe_q <= 1'b1; valr <= 1'b0; driver <= 1'b0; ftr <= 32'b0;
        tb_local <= 32'b0;
      end else begin
        if (!started && head_valid) tb_local <= 32'b0;   // start in lockstep with central tb
        else if (started)           tb_local <= tb_local + 32'b1;
        if (armed && due) begin pin_q <= valr; oe_q <= driver; end
        if (ld) begin armed <= 1'b1; ftr <= head_key; valr <= head_values[gi]; driver <= load_drive; end
        else if (armed && due) armed <= 1'b0;
      end
    end
    assign u_pin[gi] = pin_q;
    assign u_oe[gi]  = oe_q;
  end endgenerate

  always @(posedge clk) begin
    if (seq_clear) begin
      started <= 1'b0; tb <= 32'b0; late <= 1'b0; contention <= 1'b0;
      q_occ <= 5'b0; q_hiwater <= 5'b0;
    end else begin
      if (!started && head_valid) begin started <= 1'b1; tb <= 32'b0; end
      else if (started)              tb <= tb + 32'b1;
      // A2/A3: OUTPUT pins are driven by the per-pin output-compare units above (loaded
      // ahead at head arrival, firing locally); the POP + late telemetry stay central so
      // queue occupancy/backpressure are unchanged. A SAMPLE appointment is captured into
      // the RX path (below), not driven.
      if (fire && tb_diff != 32'b0) late <= 1'b1;   // fired after its deadline (overdue)
      // A11 read-while-drive: compare what we drive on the bidirectional (uio) pins
      // against what we read back (synchronized). A driven uio pin whose actual level
      // differs from intended means another device is pulling the shared line --
      // open-drain arbitration loss (I2C multi-controller, CAN) or a bus short.
      if (started && (|uio_mismatch)) contention <= 1'b1;   // sticky
      // A13: track queue occupancy + high-water mark
      q_occ <= q_occ_next;
      if (q_occ_next > q_hiwater) q_hiwater <= q_occ_next;
    end
  end

  // ---- A3 edge-capture unit (TSTAMP): one armed watcher latches the time base
  //      on the chosen edge of the watched (synchronized) pin, then disarms. ----
  reg        armed;
  reg [3:0]  watch_idx;
  reg        edge_sel;        // 1 = rising
  reg        prev_lvl;
  wire       cur_lvl   = pin_s2[watch_idx];
  wire       edge_seen = armed & (edge_sel ? (cur_lvl & ~prev_lvl)
                                           : (~cur_lvl & prev_lvl));
  // one-hot watched pin -> index (priority: lowest set bit)
  function [3:0] oh2idx(input [15:0] oh);
    integer k; begin oh2idx = 4'd0;
      for (k = 15; k >= 0; k = k - 1) if (oh[k]) oh2idx = k[3:0];
    end
  endfunction
  always @(posedge clk) begin
    if (seq_clear) begin armed <= 1'b0; watch_idx <= 4'b0; edge_sel <= 1'b0; prev_lvl <= 1'b0; end
    else begin
      if (q_arm) begin
        armed <= 1'b1; edge_sel <= q_edge;
        watch_idx <= oh2idx(q_watch);
        prev_lvl  <= pin_s2[oh2idx(q_watch)];   // seed prev with the current level
      end else if (edge_seen) begin
        armed <= 1'b0;                            // fire once, then disarm
      end
      if (armed) prev_lvl <= cur_lvl;
    end
  end

  // ---- A3/A4 RX FIFO: captured samples and timestamps. 16 x (tag[1:0], data[15:0]).
  //      tag 01 = SAMPLE (data = pin_in & mask), 10 = TSTAMP (data = tb[15:0]).
  //      Host read-back path over SPI is A4 (separate item); here the FIFO is
  //      observable for the whole-chip testbench, with a sticky overflow flag. ----
  localparam RXN = 16;
  reg [17:0] rx_mem [0:RXN-1];
  reg [4:0]  rx_wr, rx_rd;
  reg        rx_overflow;
  wire [4:0] rx_count = rx_wr - rx_rd;
  wire       rx_full  = (rx_count >= RXN);
  wire        push_s = fire & (head_kind == 2'b01);      // a SAMPLE appointment fired
  wire [17:0] rx_s   = {2'b01, (pin_s2 & head_mask)};
  wire        push_t = edge_seen;                          // a watched edge was seen
  wire [17:0] rx_t   = {2'b10, tb[15:0]};
  // minimal A4 read-back: spare input ui_in[4] = read-enable (present the FIFO head
  // word on the pins), ui_in[5] = advance (pop) -- edge-detected. The full SPI
  // serial read-back is A4; this parallel port gives the FIFO a real RTL reader (so
  // it is not synthesised away) and lets the whole-chip testbench read it out.
  wire        rx_rden = run & pin_s2[4];
  wire [17:0] rx_head = rx_mem[rx_rd[3:0]];
  assign rx_data_to_seq = rx_head[15:0];   // RXLD: feed the RX head data back to the sequencer
  reg  [1:0]  rdadv_sync;
  wire        rx_pop = (rdadv_sync == 2'b01) & rx_rden & (rx_count != 5'b0);
  wire [3:0]  rx_wr_nxt = rx_wr[3:0] + 4'd1;   // second write slot for a same-cycle double push
  // ---- A4 SERIAL read-back control (few-wire host: one MISO pin streams data out).
  //   Domain:  run=1 & ui_in[7]=1 & ui_in[4]=0  (orthogonal to the parallel port on
  //            ui_in[4], and to the A13 status word which needs ui_in[4]=1).
  //   ui_in[6] = source select: 0 = RX FIFO head data[15:0], 1 = program checksum.
  //   ui_in[0] = serial shift clock (reuses the loader's synchronised sck_rise, which
  //              is idle while run=1); each rising edge shifts out one bit, MSB first.
  //   ui_in[5] rising = latch the selected 16-bit word into the shifter; for an RX
  //              read it also advances (pops) the FIFO so the next latch gets the next
  //              entry. MISO is uo_out[7]; uo_out[6] mirrors the sticky rx_overflow.
  wire        ser_en   = run & pin_s2[7] & ~pin_s2[4];
  wire [15:0] ser_src  = pin_s2[6] ? csum16 : rx_head[15:0];
  wire        ser_load = (rdadv_sync == 2'b01) & ser_en;            // ui_in[5] rising
  wire        ser_pop  = ser_load & ~pin_s2[6] & (rx_count != 5'b0); // advance RX only
  always @(posedge clk) begin
    if (seq_clear) begin rx_wr <= 5'b0; rx_rd <= 5'b0; rx_overflow <= 1'b0; rdadv_sync <= 2'b0; end
    else begin
      rdadv_sync <= {rdadv_sync[0], pin_s2[5]};
      case ({push_s, push_t})
        2'b10: if (!rx_full) begin rx_mem[rx_wr[3:0]] <= rx_s; rx_wr <= rx_wr + 5'd1; end
               else rx_overflow <= 1'b1;
        2'b01: if (!rx_full) begin rx_mem[rx_wr[3:0]] <= rx_t; rx_wr <= rx_wr + 5'd1; end
               else rx_overflow <= 1'b1;
        2'b11: if (rx_count <= RXN - 2) begin                 // room for both
                 rx_mem[rx_wr[3:0]]  <= rx_s;                // sample first (it fired this edge)
                 rx_mem[rx_wr_nxt]   <= rx_t;
                 rx_wr <= rx_wr + 5'd2;
               end else rx_overflow <= 1'b1;
        default: ;
      endcase
      if (rx_pop | seq_rx_pop | ser_pop) rx_rd <= rx_rd + 5'd1; // parallel read, RXLD, or serial read
    end
  end

  // ---- A4 serial read-back shift register. Latched from the selected source on a
  //      ui_in[5] rising edge, then shifted out MSB-first (uo_out[7]) on each
  //      serial-clock rising edge while the serial domain is selected. ----
  reg [15:0] ser_sr;
  always @(posedge clk) begin
    if (seq_clear)              ser_sr <= 16'b0;
    else if (ser_load)          ser_sr <= ser_src;               // latch RX head / checksum
    else if (ser_en & sck_rise) ser_sr <= {ser_sr[14:0], 1'b0};  // shift out, MSB first
  end

  // ---- pin mapping ----
  //   ui_in[4] = read-back enable. With ui_in[7]=0 the RX FIFO head word is presented
  //   on the pins (A4); with ui_in[7]=1 the A13 telemetry status word is presented:
  //   uo_out = {q_hiwater[4:0], contention, rx_overflow, late}. Otherwise normal drive.
  //   (ui_in[6] is left free for a protocol input pin, e.g. UART RX in the A3 TB.)
  wire        status_sel = rx_rden & pin_s2[7];
  wire [7:0]  status_word = {q_hiwater[4:0], contention, rx_overflow, late};
  //   A4 serial-read mode (ser_en): uo_out[7] = MISO (shifter MSB, streamed out),
  //   uo_out[6] = sticky rx_overflow (dedicated status pin for a few-wire host).
  wire [7:0]  ser_word = {ser_sr[15], rx_overflow, 6'b0};
  assign uo_out  = status_sel ? status_word
                 : ser_en     ? ser_word
                 : rx_rden    ? rx_head[7:0]
                 :              pins[7:0];
  assign uio_out = rx_rden ? rx_head[15:8] : pins[15:8];
  assign uio_oe  = rx_rden ? 8'hFF         : uio_oe_r;
  wire _unused = &{ena, stalled, q_chain, shifter[31:16], q_delta[15:0],
                   rx_head[17:16], u_oe[7:0], 1'b0};
endmodule
