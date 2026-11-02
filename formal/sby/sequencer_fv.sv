// ============================================================================
// sequencer_fv.sv -- formal wrapper around the GENERATED RTL src/sequencer.v.
// Lifts the sequencer-side half of E4 (no-deadlock / progress) from
// formal/progress_z3.py onto the netlist, via hierarchical references.
//
// Internal-net map (traced from src/sequencer.v):
//   _53  = fetch_phase register (toggles every cycle; execute phase == 1)
//   _118 = combinational next value of `stalled` (_118 = _53 ? decode : 0)
//   _480 = pc (9 bit).  instr[31:28] = opcode:
//          0 LOAD 1 SET 2 SHIFT 3 SETC 4 BRNZ 5 BRPIN 6 WAITPIN.
//
// yosys's open-source frontend honours NEITHER SystemVerilog `bind` NOR
// hierarchical value references (`dut._53` would silently become a floating
// implicitly-declared wire).  So, exactly as in pifo_fv.sv, the two internal
// nets we need are lifted to real OUTPUT ports of `sequencer` by the yosys
// `expose` command in the sby [script] (expose w:_53 w:_118), and wired in
// below as ports `.\_53 (fp)` / `.\_118 (nstall)`.  src/sequencer.v is NOT
// modified.
// ============================================================================
module sequencer_fv (
    input         clock,
    input         clear,
    input [15:0]  rx_data,
    input         q_ready,
    input [15:0]  pin_in,
    input         q_empty,
    input [31:0]  instr
);
  wire [8:0]  pc;
  wire [31:0] now, shifter;
  wire        q_write, q_chain, q_is_setm, q_arm, q_edge, rx_pop_req, stalled;
  wire [15:0] q_delta, q_mask, q_watch;
  wire [3:0]  q_pin;
  wire [1:0]  q_value, q_mode, q_kind;

  // exposed internal nets (output ports added by `expose` in the sby script)
  wire        fp;      // _53  : fetch_phase register
  wire        nstall;  // _118 : combinational next value of `stalled`

  sequencer dut (
    .rx_data(rx_data), .q_ready(q_ready), .pin_in(pin_in), .q_empty(q_empty),
    .instr(instr), .clear(clear), .clock(clock),
    .pc(pc), .now(now), .q_write(q_write), .q_delta(q_delta), .q_pin(q_pin),
    .q_value(q_value), .q_chain(q_chain), .q_is_setm(q_is_setm), .q_mask(q_mask),
    .q_mode(q_mode), .q_kind(q_kind), .q_arm(q_arm), .q_watch(q_watch),
    .q_edge(q_edge), .rx_pop_req(rx_pop_req), .stalled(stalled), .shifter(shifter),
    // exposed internals:
    ._53(fp), ._118(nstall)
  );

  wire [3:0] op     = instr[31:28];

  reg f_past_valid = 1'b0;
  always @(posedge clock) f_past_valid <= 1'b1;

`ifndef WITNESS
  // -- P4a: fetch_phase toggles EVERY cycle (execute phase recurs <= 2 cy) --
  always @(posedge clock)
    if (f_past_valid && !$past(clear))
      a_fetch_toggle : assert (fp == ~$past(fp));

  // -- P1b: `stalled` is only ever raised in the execute phase -------------
  always @(posedge clock)
    a_stall_in_execute : assert (!nstall || fp);

  // -- P1d: LOAD / SETC / BRNZ never stall ---------------------------------
  always @(posedge clock)
    if (op == 4'd0 || op == 4'd3 || op == 4'd4)
      a_noStall_ops : assert (!nstall);

  // -- P4c: pc strictly advances on an executed non-stalling LOAD ----------
  always @(posedge clock)
    if (f_past_valid && !$past(clear) && $past(fp) && $past(op) == 4'd0)
      a_pc_advances : assert (pc == $past(pc) + 9'd1);

`else
  always @(posedge clock) begin
    w_reach_execute : assert (!fp);        // execute phase reachable
    w_reach_stall   : assert (!nstall);    // a justified stall reachable
  end
`endif
endmodule
