  // ===== Property (1b): SPATIAL NON-INTERFERENCE confinement on the real SoC RTL =====
  //
  // (b1) INSERT CONFINEMENT -- a thread can only ever enqueue into its OWN pins.
  //      ins_mask = raw_mask & own(cur), so (ins_mask & ~own(cur)) is identically 0.
  //      Purely combinational over the top-level issue mux -> UNBOUNDED (k-induction d=1).
  always @* begin
    a_insert_confined: assert( (ins_mask & ~own(cur)) == 16'b0 );
  end

  // (b2) PIN-UPDATE CONFINEMENT -- the shared pins register only ever changes inside the
  //      fired head's mask; bits OUTSIDE the fired head's mask are preserved every cycle
  //      (whether or not a fire happens). One register step -> UNBOUNDED (k-induction d=1).
  //      _fvstep>=1 gate keeps $past well-defined (its pre-initial value is free at t0).
  reg [3:0] _fvstep = 4'd0;
  always @(posedge clk) if (_fvstep != 4'hF) _fvstep <= _fvstep + 4'd1;
  always @(posedge clk) begin
    if ((_fvstep >= 4'd1) && !seq_clear && !$past(seq_clear))
      a_pin_confined: assert( (pins & ~$past(head_mask)) == ($past(pins) & ~$past(head_mask)) );
  end
