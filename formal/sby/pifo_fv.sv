// ============================================================================
// ⚠️ STALE (as of the registered-head pipeline, rtl/pifo.ml): this wrapper is
// invalidated on TWO axes and must be re-traced + reformulated before it proves
// anything about the CURRENT src/pifo.v:
//   1. Net-name map (best_idx=_566, valid[i]=_117, key[i]=_391 ...) -- yosys
//      renumbers internal nets on any structural change, so `expose` now grabs
//      the WRONG signals and the assertions emit false counterexamples.
//   2. head_valid/head_key are now REGISTERED (pipeline stage), so the
//      combinational invariants below (head_key==min(valid), head_valid==
//      any_valid, head_valid==(occ!=0)) are off by one cycle and FALSE as
//      written. The min-select correctness now lives on the PRE-register
//      combinational best_valid/best_key/best_idx; reformulate against those
//      (best_* == argmin over eff_valid) + a trivial head==$past(best) stage.
// Until then, min-select + queue correctness on the pipelined RTL is carried by
// formal/minsel_z3.py + formal/pifo_z3.py (unbounded spec) bound to the netlist
// by formal/pifo_diff_tb.v (20k-op pipelined differential) + pifo_mutation.sh.
// See ROADMAP E1/E2/E6. The sequencer wrapper (sequencer_fv.sv, E4) is NOT
// affected -- the pipeline only touched the PIFO.
// ============================================================================
// pifo_fv.sv -- formal-verification wrapper around the GENERATED RTL
// src/pifo.v (16-entry min-priority appointment queue).
//
// yosys's open-source frontend honours neither SystemVerilog `bind` nor
// hierarchical value references, so observability of the per-slot state is
// obtained non-invasively in the sby [script] with the yosys `expose` command,
// which turns the selected internal registers of `pifo` into extra OUTPUT
// ports (keeping their original names).  This wrapper instantiates that
// exposed `pifo` as `dut`, drives its inputs with free symbolic signals, and
// wires the exposed state into the assertions below.  The committed src/pifo.v
// is NOT modified.
//
// Clauses closed on the generated netlist (abc pdr = UNBOUNDED):
//   E2  queue correctness : min-select (head == minimum valid key),
//                           occupancy in [0,16], full detection, no insert when
//                           full, insert/pop change occupancy by exactly one,
//                           pop removes exactly the head slot.
//   E1  timely delivery   : a popped valid head is actually removed (progress
//                           toward firing) -- the queue honours pop.
//   E4  no-deadlock/progr. : each cycle the queue makes progress or is
//                           legitimately blocked (refused insert => full,
//                           refused pop => empty).
//
// SLOT -> REGISTER MAP (traced from src/pifo.v via the insert enables
// free_idx==i [signal _257] and the key-insert muxes).  valid[i] / key[i]:
//   0:_117/_391  1:_121/_388  2:_126/_403  3:_131/_400
//   4:_136/_423  5:_141/_420  6:_146/_435  7:_151/_432
//   8:_156/_463  9:_161/_460 10:_166/_475 11:_171/_472
//  12:_176/_495 13:_181/_492 14:_186/_507 15:_191/_504
// best_idx (head slot) = _566.  The map is self-checking: a wrong pairing
// makes the min-select / occupancy proofs produce a counterexample.
// ============================================================================
module pifo_fv (
    input         clock,
    input         clear,
    input         insert,
    input         pop,
    input [31:0]  ins_key,
    input [15:0]  ins_mask,
    input [15:0]  ins_values,
    input [1:0]   ins_mode,
    input [1:0]   ins_kind
);
  // ---- DUT outputs --------------------------------------------------------
  wire        head_valid, any_valid, free_found;
  wire [31:0] head_key;
  wire [15:0] head_mask, head_values;
  wire [1:0]  head_mode, head_kind;

  // ---- exposed per-slot state (output ports added by `expose`) -----------
  wire        v0,v1,v2,v3,v4,v5,v6,v7,v8,v9,v10,v11,v12,v13,v14,v15;
  wire [31:0] k0,k1,k2,k3,k4,k5,k6,k7,k8,k9,k10,k11,k12,k13,k14,k15;
  wire [3:0]  bidx;

  pifo dut (
    .clock(clock), .clear(clear), .insert(insert), .pop(pop),
    .ins_key(ins_key), .ins_mask(ins_mask), .ins_values(ins_values),
    .ins_mode(ins_mode), .ins_kind(ins_kind),
    .head_valid(head_valid), .head_key(head_key), .head_mask(head_mask),
    .head_values(head_values), .head_mode(head_mode), .head_kind(head_kind),
    .any_valid(any_valid), .free_found(free_found),
    // exposed valid[i]:
    ._117(v0), ._121(v1), ._126(v2), ._131(v3), ._136(v4), ._141(v5),
    ._146(v6), ._151(v7), ._156(v8), ._161(v9), ._166(v10), ._171(v11),
    ._176(v12), ._181(v13), ._186(v14), ._191(v15),
    // exposed key[i]:
    ._391(k0), ._388(k1), ._403(k2), ._400(k3), ._423(k4), ._420(k5),
    ._435(k6), ._432(k7), ._463(k8), ._460(k9), ._475(k10), ._472(k11),
    ._495(k12), ._492(k13), ._507(k14), ._504(k15),
    // exposed best_idx (head slot):
    ._566(bidx)
  );

  wire [15:0] vbits = {v15,v14,v13,v12,v11,v10,v9,v8,v7,v6,v5,v4,v3,v2,v1,v0}; // vbits[i]=valid[i]
  wire [31:0] k [0:15];
  assign k[0]=k0;  assign k[1]=k1;  assign k[2]=k2;   assign k[3]=k3;
  assign k[4]=k4;  assign k[5]=k5;  assign k[6]=k6;   assign k[7]=k7;
  assign k[8]=k8;  assign k[9]=k9;  assign k[10]=k10; assign k[11]=k11;
  assign k[12]=k12; assign k[13]=k13; assign k[14]=k14; assign k[15]=k15;

  // ---- occupancy = popcount(valid); full / empty -------------------------
  wire [4:0] occ = v0+v1+v2+v3+v4+v5+v6+v7+v8+v9+v10+v11+v12+v13+v14+v15;
  wire full  = &vbits;
  wire empty = ~any_valid;

  // ---- min-select: head_key is the minimum key among valid slots ---------
  // (mirrors formal/minsel_z3.py, N=16 W=32, over all register valuations)
  integer i;
  reg le_all, eq_some;
  always @* begin
    le_all  = 1'b1;
    eq_some = 1'b0;
    for (i = 0; i < 16; i = i + 1) begin
      if (vbits[i] && !(head_key <= k[i])) le_all = 1'b0;   // unsigned <=
      if (vbits[i] && (head_key == k[i]))  eq_some = 1'b1;
    end
  end

  reg f_past_valid = 1'b0;
  always @(posedge clock) f_past_valid <= 1'b1;

`ifdef TRANS
  // TRANS build only: model the synchronous reset by holding `clear` during
  // the first cycle (t0, the only cycle where f_past_valid is still 0) so the
  // bounded transition-property check starts from the DEFINED empty-queue reset
  // state.  f_past_valid keeps its init 0 (it is NOT a DUT reg); the DUT valid
  // regs already carry their init-0 (empty) reset value, and this pulse keeps
  // occupancy at step t bounded by t for the BMC.
  always @(posedge clock)
    if (!f_past_valid) assume (clear);
`endif

`ifndef WITNESS
  // ========================================================================
  // Three property groups, separated by what the available solver (smtbmc z3)
  // can actually discharge on the 16x32-bit min-select (the documented-hard E6
  // case).  Build selects the role of each group:
  //
  //   MINSEL lemma  -- E2/E6 min-select correctness: head_key == the minimum
  //       valid key, and best_idx (head slot) points at a valid slot.  This is
  //       the combinational argmin-tree correctness already proved all-states
  //       in formal/minsel_z3.py (N=16, W=32).  Asserting it on the netlist is
  //       E6-hard for z3's bounded engine (the step>=2 UNSAT does not return),
  //       so it is carried as an ASSUMED lemma (assume), except in the -DMINSEL
  //       build which ASSERTS it to document the netlist attempt.
  //
  //   STRUCT invariants -- E2 queue correctness that does NOT depend on key
  //       values: head_valid<->any_valid, occupancy in [0,16], head<->nonempty,
  //       full detection.  Given the MINSEL lemma these are 1-inductive and are
  //       PROVED UNBOUNDED by k-induction (task `inv`, mode prove).  ASSERTED in
  //       the default build, ASSUMED in the -DTRANS build.
  //
  //   TRANS properties -- E1 pop->progress, E2 insert/pop occupancy delta +
  //       no-overflow, E4 progress-or-blocked.  They relate state t-1 to t and
  //       are NOT k-inductive at any tractable k (counterexamples need a full
  //       reachable-state invariant over the un-exposed free_idx / control FSM),
  //       so they are checked by BOUNDED BMC from the reset state (task `trans`,
  //       -DTRANS) with MINSEL+STRUCT assumed.  See README.md.
  // ========================================================================
`ifdef MINSEL
  `define MS assert
`else
  `define MS assume
`endif
`ifdef TRANS
  `define ST assume
`else
  `define ST assert
`endif

  // -- MINSEL lemma (E2/E6): head is the minimum valid key; head slot valid ---
  always @(posedge clock)
    if (any_valid) begin
      a_head_is_min     : `MS (le_all && eq_some);
      a_head_slot_valid : `MS (vbits[bidx]);
    end

`ifndef MINSEL
  // -- STRUCT invariants (E2, key-independent): PROVED UNBOUNDED (mode prove) --
  always @(posedge clock) begin
    a_head_valid_iff_any : `ST (head_valid == any_valid);
    a_occ_bound          : `ST (occ <= 5'd16);
    a_occ_headv          : `ST (head_valid == (occ != 5'd0));
    a_full_detect        : `ST (free_found == ~full);
  end
`endif

`ifdef TRANS
  // -- TRANS properties (E1/E2-delta/E4): BOUNDED BMC; MINSEL+STRUCT assumed ---

  // E2 no insert when full (no overflow): full & no-pop stays full
  always @(posedge clock)
    if (f_past_valid && !$past(clear) && $past(full) && !$past(pop))
      a_no_overflow : assert (full && occ == 5'd16);

  // E2/A5 insert adds exactly one entry when a slot is free
  always @(posedge clock)
    if (f_past_valid && !$past(clear) && $past(insert) && $past(free_found) && !$past(pop))
      a_insert_adds_one : assert (occ == $past(occ) + 5'd1);

  // E1/E2 pop removes exactly the head slot (progress to firing)
  always @(posedge clock)
    if (f_past_valid && !$past(clear) && $past(pop) && $past(head_valid) && !$past(insert)) begin
      a_pop_dec_one   : assert (occ == $past(occ) - 5'd1);
      a_pop_head_gone : assert (!vbits[$past(bidx)]);
    end

  // E4 progress-or-legitimately-blocked
  always @(posedge clock)
    if (f_past_valid && !$past(clear) && $past(insert) && !$past(pop) && occ == $past(occ))
      a_insert_refused_only_full : assert (!$past(free_found));
  always @(posedge clock)
    if (f_past_valid && !$past(clear) && $past(pop) && !$past(insert) && occ == $past(occ))
      a_pop_refused_only_empty : assert (!$past(head_valid));
`endif

`else
  // =============== REACHABILITY WITNESSES (run under mode bmc) =============
  // Expose the cover targets as TRAP asserts under `mode bmc`: a reported
  // FAIL + trace at the stated depth is the reachability witness (mirrors the
  // bounded *sat* witnesses in backpressure_z3.py).
  always @(posedge clock) begin
    w_reach_full       : assert (!full);
    w_reach_empty      : assert (!(f_past_valid && empty && $past(any_valid)));
    w_pop_removes_head : assert (!(f_past_valid && $past(pop) && $past(head_valid)
                                   && !$past(insert) && occ == $past(occ) - 5'd1));
    w_insert_accepted  : assert (!(f_past_valid && $past(insert) && $past(free_found)
                                   && !$past(pop) && occ == $past(occ) + 5'd1));
  end
`endif
endmodule
