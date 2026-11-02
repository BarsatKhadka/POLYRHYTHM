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

  // PIPELINED reference (mirrors the registered-head PIFO): the combinational best
  // is computed over eff_valid (the slot popped THIS cycle is masked out), and the
  // visible head is that best REGISTERED one cycle -- exactly the design's pipeline.
  // Combinational best over eff_valid:
  reg           c_valid; reg [KW-1:0] c_key; reg [3:0] c_idx;
  reg           r_free_found; reg [3:0] r_free_idx;
  reg           ev;  // eff-valid of slot i
  // registered head snapshot (the pipeline stage) -- declared before the comb block
  // below references r_head_valid/r_head_idx in the eff_valid pop-mask.
  reg           r_head_valid; reg [KW-1:0] r_head_key; reg [3:0] r_head_idx;
  reg [MW-1:0]  r_head_mask;  reg [VW-1:0] r_head_values; reg [MDW-1:0] r_head_mode; reg [KDW-1:0] r_head_kind;
  always @(*) begin
    c_valid = 0; c_key = {KW{1'b1}}; c_idx = 0;
    for (i = 0; i < N; i = i + 1) begin
      ev = rvalid[i] && !(pop && r_head_valid && (r_head_idx == i[3:0]));  // mask the slot being popped
      if (ev && (!c_valid || rkey[i] < c_key)) begin
        c_valid = 1; c_key = rkey[i]; c_idx = i[3:0];
      end
    end
    r_free_found = 0; r_free_idx = 0;
    for (i = N-1; i >= 0; i = i - 1)
      if (!rvalid[i]) begin r_free_found = 1; r_free_idx = i[3:0]; end
  end
  wire          r_any_valid = (|{rvalid[0],rvalid[1],rvalid[2],rvalid[3],rvalid[4],rvalid[5],rvalid[6],rvalid[7],rvalid[8],rvalid[9],rvalid[10],rvalid[11],rvalid[12],rvalid[13],rvalid[14],rvalid[15]});

  always #5 clock = ~clock;

  integer cyc, errors = 0, checks = 0;
  reg [63:0] rnd;

  // apply the clock edge to the reference: register the head snapshot, then pop the
  // registered head's slot + insert into a free slot (same ordering as the RTL).
  task ref_step;
    reg       old_hv;
    reg [3:0] old_hi;
    begin
      // capture the OLD registered head (the RTL's pop + eff_valid both key off the
      // pre-edge head_idx_r/head_valid_r, so the slot cleared is the old head's slot)
      old_hv = r_head_valid; old_hi = r_head_idx;
      // latch the new head snapshot = combinational best over eff_valid (c_* was
      // computed above using the OLD r_head_*, matching the RTL pipeline register)
      r_head_valid = c_valid; r_head_key = c_key; r_head_idx = c_idx;
      r_head_mask = rmask[c_idx]; r_head_values = rvalues[c_idx];
      r_head_mode = rmode[c_idx]; r_head_kind = rkind[c_idx];
      // pop clears the OLD head's slot; insert fills the lowest free slot (free_idx is
      // the old head's slot can never equal free_idx: the old head slot was valid)
      if (pop && old_hv) rvalid[old_hi] = 1'b0;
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
    r_head_valid = 0; r_head_idx = 0;   // match the DUT's clear-reset head register
    clear = 1; insert = 0; pop = 0;
    @(negedge clock); @(negedge clock); clear = 0;
    for (cyc = 0; cyc < 20000; cyc = cyc + 1) begin
      rnd = {$random, $random};
      insert     = rnd[0];
      pop        = rnd[1];
      ins_key    = rnd[33:2];         // 32-bit key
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
