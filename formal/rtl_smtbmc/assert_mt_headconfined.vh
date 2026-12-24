  // ===== Property (1b cont.): EVERY registered head mask is confined to ONE owner =====
  // Because every insert is masked by own(cur), no appointment stored in the shared PIFO
  // can carry a pin outside its inserter's ownership set. Hence the popped head_mask is a
  // subset of exactly ONE thread's ownership (t0={0}, t1={1,2}, t2={3,4}, t3={5,6,7}), or
  // empty. Together with (b2) this is what makes a fired head unable to touch another
  // thread's pins. This is an invariant over the *internal PIFO contents*; the head only
  // exposes the top cell, so from the SoC ports it is NOT k-inducible (a non-head cell
  // could violate then surface). We therefore prove it BOUNDED by BMC from a forced RESET
  // (PIFO cleared at t0, then only confined masks ever enter). The UNBOUNDED two-trace
  // version lives in the z3 model (formal/noninterference_z3.py).
  //
  // Formal reset harness: _fvstep starts at 0 (FF init), reset is assumed asserted at t0
  // so the PIFO is cleared; the invariant is asserted from the next step onward.
  reg [3:0] _fvstep = 4'd0;
  always @(posedge clk) if (_fvstep != 4'hF) _fvstep <= _fvstep + 4'd1;
  always @* begin
    assume(_fvstep != 4'd0 || rst_n == 1'b0);   // t0: reset asserted -> PIFO cleared
    if ((_fvstep >= 4'd1) && head_valid)
      a_head_confined: assert( ((head_mask & ~16'h0001) == 16'b0)
                            || ((head_mask & ~16'h0006) == 16'b0)
                            || ((head_mask & ~16'h0018) == 16'b0)
                            || ((head_mask & ~16'h00E0) == 16'b0) );
  end
