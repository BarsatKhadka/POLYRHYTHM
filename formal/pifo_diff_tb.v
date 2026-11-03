// pifo_diff_tb.v -- differential test of the GENERATED PIFO RTL (src/pifo.v,
// emitted from lib Hardcaml) against an INDEPENDENT, spec-first reference model
// of a 16-entry min-priority queue, over many random insert/pop sequences.
//
// Purpose: port the PIFO correctness EVIDENCE onto the actual generated RTL.
// The z3 proof (formal/pifo_z3.py) establishes the transition SPEC is correct;
// this shows the generated RTL obeys that spec (RTL == independent model), so
// the two together cover "the block is right AND the generated RTL is the block."
// The reference is written from the queue spec, not copied from the design, so a
// shared coding mistake cannot hide (hostile differential, research_landscape.md).
//
// A2: the queue key is 32-bit (wrap-safe horizon, A1) and the payload is the wide
// atomic-write tuple (mask[16], values[16], mode[2]); the ordering/compare/free
// logic is unchanged, so this differential still targets exactly that logic.
//
//   iverilog -g2012 -o /tmp/pifodiff.vvp formal/pifo_diff_tb.v src/pifo.v
//   vvp /tmp/pifodiff.vvp
`timescale 1ns/1ps
`default_nettype none
module pifo_diff_tb;
  localparam N = 16, KW = 32, MW = 16, VW = 16, MDW = 2, KDW = 2;

  reg clock = 0, clear = 0, insert = 0, pop = 0;
  reg [KW-1:0]  ins_key = 0;
  reg [MW-1:0]  ins_mask = 0;
  reg [VW-1:0]  ins_values = 0;
  reg [MDW-1:0] ins_mode = 0;
  reg [KDW-1:0] ins_kind = 0;

  wire head_valid, any_valid, free_found;
  wire [KW-1:0]  head_key;
  wire [MW-1:0]  head_mask;
  wire [VW-1:0]  head_values;
  wire [MDW-1:0] head_mode;
  wire [KDW-1:0] head_kind;

  // ---- DUT: the generated RTL ----
  pifo dut (.clock(clock), .clear(clear), .insert(insert), .ins_key(ins_key),
            .ins_mask(ins_mask), .ins_values(ins_values), .ins_mode(ins_mode),
            .ins_kind(ins_kind), .pop(pop), .head_valid(head_valid), .head_key(head_key),
            .head_mask(head_mask), .head_values(head_values), .head_mode(head_mode),
            .head_kind(head_kind), .any_valid(any_valid), .free_found(free_found));

  // ---- independent reference model (spec-first) ----
  reg           rvalid  [0:N-1];
  reg [KW-1:0]  rkey    [0:N-1];
  reg [MW-1:0]  rmask   [0:N-1];
  reg [VW-1:0]  rvalues [0:N-1];
  reg [MDW-1:0] rmode   [0:N-1];
  reg [KDW-1:0] rkind   [0:N-1];
  integer i;

  // SORTED-QUEUE reference (mirrors the sorted shift-register PIFO): the head is simply the
  // MINIMUM-key valid entry, and it is visible with ONE cycle of latency -- exactly the DUT's
  // cell[0] register (the arrays below update at the clock edge in ref_step, so the
  // combinational min over them is what the DUT's registered head shows next cycle). pop
  // removes the current minimum; insert fills a free slot. Ties: lowest index -- irrelevant
  // here (random 32-bit keys essentially never collide), and the design's true tie-break is
  // issue order (the shift-register keeps earlier inserts ahead of equal-key later ones).
  reg           h_valid; reg [KW-1:0] h_key; reg [3:0] h_idx;
  reg           r_free_found; reg [3:0] r_free_idx;
  always @(*) begin
    h_valid = 0; h_key = {KW{1'b1}}; h_idx = 0;
    for (i = 0; i < N; i = i + 1)
      if (rvalid[i] && (!h_valid || rkey[i] < h_key)) begin
        h_valid = 1; h_key = rkey[i]; h_idx = i[3:0];
      end
    r_free_found = 0; r_free_idx = 0;
    for (i = N-1; i >= 0; i = i - 1)
      if (!rvalid[i]) begin r_free_found = 1; r_free_idx = i[3:0]; end
  end
  // reference head outputs = combinational min over the (1-cycle-latency) arrays
  wire          r_head_valid  = h_valid;
  wire [KW-1:0] r_head_key    = h_key;
  wire [MW-1:0] r_head_mask   = rmask[h_idx];
  wire [VW-1:0] r_head_values = rvalues[h_idx];
  wire [MDW-1:0] r_head_mode  = rmode[h_idx];
  wire [KDW-1:0] r_head_kind  = rkind[h_idx];
  wire          r_any_valid = (|{rvalid[0],rvalid[1],rvalid[2],rvalid[3],rvalid[4],rvalid[5],rvalid[6],rvalid[7],rvalid[8],rvalid[9],rvalid[10],rvalid[11],rvalid[12],rvalid[13],rvalid[14],rvalid[15]});

  always #5 clock = ~clock;

  integer cyc, errors = 0, checks = 0;
  integer niters, seed_arg, seed_discard;
  reg [63:0] rnd;

  // apply the clock edge to the reference: pop removes the current MINIMUM entry; insert
  // fills a free slot. (The SoC only issues insert when free_found, which the stimulus below
  // mirrors, so there is no insert-when-full case.)
  task ref_step;
    begin
      if (pop && h_valid) rvalid[h_idx] = 1'b0;
      if (insert && r_free_found) begin
        rvalid[r_free_idx]  = 1'b1; rkey[r_free_idx]    = ins_key;
        rmask[r_free_idx]   = ins_mask; rvalues[r_free_idx] = ins_values;
        rmode[r_free_idx]   = ins_mode; rkind[r_free_idx]  = ins_kind;
      end
    end
  endtask

  task compare; begin
    checks = checks + 1;
    if (head_valid !== r_head_valid || any_valid !== r_any_valid ||
        free_found !== r_free_found ||
        (r_head_valid && (head_key !== r_head_key || head_mask !== r_head_mask ||
                          head_values !== r_head_values || head_mode !== r_head_mode ||
                          head_kind !== r_head_kind))) begin
      errors = errors + 1;
      if (errors <= 10)
        $display("MISMATCH cyc=%0d: DUT(hv=%b key=%0d mask=%h val=%h mode=%b ff=%b) REF(hv=%b key=%0d mask=%h val=%h mode=%b ff=%b)",
          cyc, head_valid, head_key, head_mask, head_values, head_mode, free_found,
          r_head_valid, r_head_key, r_head_mask, r_head_values, r_head_mode, r_free_found);
    end
  end endtask

  initial begin
    for (i = 0; i < N; i = i + 1) rvalid[i] = 0;
    clear = 1; insert = 0; pop = 0;
    // stress knobs (backward-compatible defaults: 20000 iters, default $random seed)
    if (!$value$plusargs("ITERS=%d", niters)) niters = 20000;
    if ($value$plusargs("SEED=%d", seed_arg)) seed_discard = $random(seed_arg);
    @(negedge clock); @(negedge clock); clear = 0;
    for (cyc = 0; cyc < niters; cyc = cyc + 1) begin
      rnd = {$random, $random};
      // insert only when a free slot exists (the SoC gates insert by free_found); set the
      // key FIRST so r_free_found below reflects this cycle's state.
      ins_key    = rnd[33:2];         // 32-bit key
      insert     = rnd[0] & r_free_found;
      pop        = rnd[1];
      ins_mask   = rnd[49:34];
      ins_values = rnd[33:18];        // overlap in bits is fine -- just random payload
      ins_mode   = rnd[51:50];
      ins_kind   = rnd[53:52];
      #1 compare;                     // compare combinational outputs for this state/op
      ref_step;                       // advance reference model
      @(negedge clock);               // advance DUT (clocked)
    end
    if (errors == 0)
      $display("PIFO-DIFF PASS: generated src/pifo.v == independent reference over %0d checks (random insert/pop, 32-bit key + wide A2 payload).", checks);
    else
      $display("PIFO-DIFF FAIL: %0d mismatches over %0d checks", errors, checks);
    $finish;
  end
endmodule
`default_nettype wire
