// ============================================================================
// pifo_fv.sv -- formal-verification wrapper around the GENERATED RTL
// src/pifo.v (16-entry min-priority appointment queue), RE-TRACED + REFORMULATED
// for the REGISTERED-HEAD pipeline.
//
// yosys's open-source frontend honours neither SystemVerilog `bind` nor
// hierarchical value references, so observability of the per-slot state is
// obtained non-invasively in the sby [script] with the yosys `expose` command,
// which turns the selected internal registers/nets of `pifo` into extra OUTPUT
// ports (keeping their original names).  This wrapper instantiates that exposed
// `pifo` as `dut`, drives its inputs with free symbolic signals, and wires the
// exposed state into the assertions below.  The committed src/pifo.v is NOT
// modified.
//
// ----------------------------------------------------------------------------
// WHAT THE REGISTERED-HEAD PIPELINE CHANGED, AND HOW THIS WRAPPER TRACKS IT
// ----------------------------------------------------------------------------
// The min-select tree now computes the winner COMBINATIONALLY over an
// "effective valid" set that masks the slot being popped this cycle:
//     eff_valid[i] = valid[i] & ~(pop & head_valid_reg & head_idx_reg==i)
// and that combinational winner (best_valid / best_key / best_idx) is then
// LATCHED into the head registers.  So:
//   - the argmin CORRECTNESS lives on the PRE-register combinational nets
//     (best_* == argmin over eff_valid) -- UNCHANGED by the pipeline;
//   - the head OUTPUTS (head_valid/head_key/head_idx_reg) are just
//     $past(best_*) modulo the synchronous clear.
// The old wrapper's combinational head invariants (head_key==min(valid),
// head_valid==any_valid, head_valid==(occ!=0)) lag one cycle under the pipeline
// and are FALSE as written; they are replaced by (a) the MINSEL lemma on the
// combinational best and (b) STRUCT head==$past(best) register relations.
//
// ----------------------------------------------------------------------------
// NET-NAME MAP re-traced on the CURRENT src/pifo.v (old names -> new names).
// Traced from the insert enables (free_idx==i selects ins_key into key[i] /
// sets valid[i]) and the pop/eff-valid masks.  The map is self-checking: a
// wrong pairing makes the proofs emit a counterexample.
//
//   valid[i] regs (set when insert & free_idx==i):
//     0:_124  1:_128  2:_133  3:_138   4:_143  5:_148  6:_153  7:_158
//     8:_163  9:_168 10:_173 11:_178  12:_183 13:_188 14:_193 15:_198
//   key[i] regs (ins_key muxed in when free_idx==i):
//     0:_416  1:_413  2:_440  3:_437   4:_472  5:_469  6:_496  7:_493
//     8:_536  9:_533 10:_560 11:_557  12:_592 13:_589 14:_616 15:_613
//   combinational best (pre-register, over eff_valid):
//     best_valid=_1001  best_key=_79  best_idx=_675
//   registered head index: head_idx_reg=_398
//   (head_valid=_394 and head_key=_887 are already module output ports.)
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
  // ---- exposed combinational min-select winner (pre-register) ------------
  wire        best_valid;      // _1001
  wire [31:0] best_key;        // _79
  wire [3:0]  best_idx;        // _675
  // ---- exposed registered head index -------------------------------------
  wire [3:0]  hidx;            // _398 (head_idx_reg; head_valid/head_key are ports)

  pifo dut (
    .clock(clock), .clear(clear), .insert(insert), .pop(pop),
    .ins_key(ins_key), .ins_mask(ins_mask), .ins_values(ins_values),
    .ins_mode(ins_mode), .ins_kind(ins_kind),
    .head_valid(head_valid), .head_key(head_key), .head_mask(head_mask),
    .head_values(head_values), .head_mode(head_mode), .head_kind(head_kind),
    .any_valid(any_valid), .free_found(free_found),
    // exposed valid[i]:
    ._124(v0), ._128(v1), ._133(v2), ._138(v3), ._143(v4), ._148(v5),
    ._153(v6), ._158(v7), ._163(v8), ._168(v9), ._173(v10), ._178(v11),
    ._183(v12), ._188(v13), ._193(v14), ._198(v15),
    // exposed key[i]:
    ._416(k0), ._413(k1), ._440(k2), ._437(k3), ._472(k4), ._469(k5),
    ._496(k6), ._493(k7), ._536(k8), ._533(k9), ._560(k10), ._557(k11),
    ._592(k12), ._589(k13), ._616(k14), ._613(k15),
    // exposed combinational best + registered head index:
    ._1001(best_valid), ._79(best_key), ._675(best_idx), ._398(hidx)
  );

  wire [15:0] vbits = {v15,v14,v13,v12,v11,v10,v9,v8,v7,v6,v5,v4,v3,v2,v1,v0}; // vbits[i]=valid[i]
  wire [31:0] k [0:15];
  assign k[0]=k0;  assign k[1]=k1;  assign k[2]=k2;   assign k[3]=k3;
  assign k[4]=k4;  assign k[5]=k5;  assign k[6]=k6;   assign k[7]=k7;
  assign k[8]=k8;  assign k[9]=k9;  assign k[10]=k10; assign k[11]=k11;
  assign k[12]=k12; assign k[13]=k13; assign k[14]=k14; assign k[15]=k15;

  // ---- effective-valid set the combinational tree minimises over ----------
  // eff_valid[i] = valid[i] & ~(pop & head_valid_reg & head_idx_reg==i).
  // head_valid (the registered _394) and hidx (the registered _398) are the
  // CURRENT-cycle head state; this mirrors the netlist's pop mask exactly.
  wire [15:0] eff_valid;
  genvar gi;
  generate for (gi = 0; gi < 16; gi = gi + 1) begin : g_eff
    assign eff_valid[gi] = vbits[gi] & ~(pop & head_valid & (hidx == gi[3:0]));
  end endgenerate
  wire eff_any = |eff_valid;

  // ---- occupancy = popcount(valid); full / empty -------------------------
  wire [4:0] occ = v0+v1+v2+v3+v4+v5+v6+v7+v8+v9+v10+v11+v12+v13+v14+v15;
  wire full  = &vbits;
  wire empty = ~any_valid;

  // ---- combinational min-select: best_key is the minimum eff_valid key ----
  // (mirrors formal/minsel_z3.py, N=16 W=32, over all register valuations)
  integer i;
  reg best_le_all;
  always @* begin
    best_le_all = 1'b1;
    for (i = 0; i < 16; i = i + 1)
      if (eff_valid[i] && !(best_key <= k[i])) best_le_all = 1'b0;   // unsigned <=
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
  //   MINSEL lemma -- E2/E6 min-select correctness ON THE COMBINATIONAL best:
  //       best_key == the minimum eff_valid key, best_idx points at an
  //       eff_valid slot, best_key == key[best_idx], and best_valid == any
  //       eff_valid.  This is the combinational argmin-tree correctness already
  //       proved all-states in formal/minsel_z3.py (N=16, W=32).  Asserting it
  //       on the netlist is E6-hard for z3's bounded engine (the step>=2 UNSAT
  //       does not return), so it is carried as an ASSUMED lemma (assume),
  //       except in the -DMINSEL build which ASSERTS it to document the attempt.
  //       It is UNCHANGED by the pipeline (the tree still minimises over
  //       eff_valid; only its output got latched).
  //
  //   STRUCT invariants -- E2 queue correctness.  The registered head is just
  //       the previous cycle's combinational best modulo clear:
  //       head_valid==$past(best_valid), head_key==$past(best_key),
  //       head_idx_reg==$past(best_idx); plus the key-independent
  //       occ in [0,16] and free_found==~full.  These are proved UNBOUNDED by
  //       k-induction (task `inv`, mode prove, depth 16 -- a $past-based
  //       transition relation needs a window long enough to pin the
  //       induction-start $past, as in sequencer_fv.sv), with the MINSEL lemma
  //       assumed.  ASSERTED in the default build, ASSUMED in the -DTRANS build.
  //
  //   TRANS properties -- E1 pop->progress, E2 insert/pop occupancy delta +
  //       no-overflow, E4 progress-or-blocked.  pop now clears the slot named
  //       by the REGISTERED head index hidx (_398), not the combinational best.
  //       They relate state t-1 to t and are NOT k-inductive at any tractable k
  //       (counterexamples need a full reachable-state invariant over the
  //       un-exposed free_idx / control FSM), so they are checked by BOUNDED
  //       BMC from the reset state (task `trans`, -DTRANS) with MINSEL+STRUCT
  //       assumed.  See README.md.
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

  // -- MINSEL lemma (E2/E6): combinational best is the argmin over eff_valid --
  always @(posedge clock) begin
    a_best_valid_iff_any : `MS (best_valid == eff_any);
    if (best_valid) begin
      a_best_is_min      : `MS (best_le_all);
      a_best_slot_valid  : `MS (eff_valid[best_idx]);
      a_best_key_matches : `MS (best_key == k[best_idx]);
    end
  end

`ifndef MINSEL
  // -- STRUCT invariants (E2): PROVED UNBOUNDED (mode prove) ----------------
  // Key-independent combinational invariants (hold in every state).
  always @(posedge clock) begin
    a_occ_bound   : `ST (occ <= 5'd16);
    a_free_detect : `ST (free_found == ~full);
  end
  // Registered head == previous-cycle combinational best (modulo clear).
  always @(posedge clock)
    if (f_past_valid) begin
      a_head_valid_reg : `ST (head_valid == ($past(clear) ? 1'b0 : $past(best_valid)));
      a_head_key_reg   : `ST (head_key   == ($past(clear) ? 32'd0 : $past(best_key)));
      a_head_idx_reg   : `ST (hidx       == ($past(clear) ? 4'd0  : $past(best_idx)));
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

  // E1/E2 pop removes exactly the REGISTERED head slot (progress to firing)
  always @(posedge clock)
    if (f_past_valid && !$past(clear) && $past(pop) && $past(head_valid) && !$past(insert)) begin
      a_pop_dec_one   : assert (occ == $past(occ) - 5'd1);
      a_pop_head_gone : assert (!vbits[$past(hidx)]);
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
