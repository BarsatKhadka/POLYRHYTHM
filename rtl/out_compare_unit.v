// out_compare_unit.v -- per-pin OUTPUT-COMPARE unit (distributed-firing redesign, step 1).
//
// The slow-corner timing limit is the CENTRAL fire decision broadcasting to 16 spread
// pad-ring output registers in one cycle. Grounded in distributed-clock theory (PTP /
// TrueTime / synchrophasors "act at time T", and MCU/GPIOCP output-compare channel
// locality -- see docs/timing_redesign.md), we move the firing LOCAL to each pin: the
// shared appointment queue DISPATCHES an appointment's (fire_time, value) into this unit
// ahead of its fire-time (a patient, off-critical-path write), and the unit fires LOCALLY
// when its local time-base copy reaches fire_time -- no cross-die broadcast at the
// critical instant. On-chip the time base is replicated bit-exactly (ε=0), so each unit's
// `tb` is identical to the central one; the only timed path left per pin is a LOCAL
// 32-bit wrap-safe compare placed next to its pad.
//
// Edge-exactness (the invariant that lets this replace the central path with NO behaviour
// change): the unit fires on `tb >= fire_time` (wrap-safe serial compare, A1), latching the
// value on that posedge -- identical cycle to the central `fire = started & head_valid &
// due; pins <= masked_write`. So an isolated appointment lands its edge on exactly the same
// tick as today. This file is the standalone, test-gated building block; SoC integration
// (the PIFO->unit dispatch, the 16 units, same-pin back-to-back) is the staged next work.
`default_nettype none
module out_compare_unit (
    input  wire        clk,
    input  wire        rst,        // synchronous: disarm, pin low, oe driving
    input  wire [31:0] tb,         // local (bit-exact) time-base copy
    // dispatch load (from the shared queue, ahead of fire_time):
    input  wire        load,       // pulse: arm a pending edge for this pin
    input  wire [31:0] load_ft,    // its absolute fire-time
    input  wire        load_val,   // the value to drive at fire-time
    input  wire        load_drive, // 1 = DRIVE this pin, 0 = release (HIZ) at fire-time
    // outputs:
    output reg         pin_q,      // driven pin value
    output reg         oe_q,       // output-enable (1 = driving)
    output wire        busy,       // this unit still holds a pending edge (dispatch backpressure)
    output reg         fired,      // 1-cycle pulse the cycle the edge is applied
    output reg         late        // sticky: the edge was applied after its fire-time
);
  reg        armed;
  reg [31:0] ft;
  assign busy = armed;
  reg        val, drive;
  // LOCAL wrap-safe "due or overdue" (A1): tb - ft non-negative in signed 32-bit. This is
  // the ONLY 32-bit path per unit, and it is placed next to the pad, not fanned out.
  wire [31:0] diff = tb - ft;
  wire        due  = armed & ~diff[31];

  always @(posedge clk) begin
    if (rst) begin
      armed <= 1'b0; pin_q <= 1'b0; oe_q <= 1'b1; fired <= 1'b0; late <= 1'b0;
    end else begin
      fired <= 1'b0;
      // Fire the currently-armed appointment the cycle it is due (compare uses the
      // REGISTERED fire-time -> a LOCAL compare, no cross-die broadcast). Firing and an
      // arriving load COEXIST in the same cycle: we apply the due value AND latch the new
      // load as the next pending edge. This is the crucial property for correctness under
      // the single shared fire port -- a stream of same-pin appointments is serialized one
      // per cycle through the queue head, and a pending fire must NOT be dropped when the
      // next appointment's load arrives the very next cycle (last-writer-wins is preserved).
      if (armed && due) begin
        pin_q <= val;          // LOCAL masked write -- value was pre-loaded, no broadcast
        oe_q  <= drive;
        fired <= 1'b1;
        if (diff != 32'b0) late <= 1'b1;   // applied after fire_time (overdue/serialized)
      end
      if (load) begin
        armed <= 1'b1; ft <= load_ft; val <= load_val; drive <= load_drive;
      end else if (armed && due) begin
        armed <= 1'b0;         // fired and no new edge arriving -> idle
      end
    end
  end
endmodule
`default_nettype wire
