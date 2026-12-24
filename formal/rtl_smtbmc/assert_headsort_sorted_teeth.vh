  // ===== TEETH for (1a sorted): the SAME reset-anchored sorted assert but WITHOUT the
  // monotone-insert assume. The sorted invariant is NOT a theorem of the RTL alone -- it
  // depends on the sequencer's monotone-enqueue contract. Dropping that assume MUST yield
  // a counterexample (an out-of-order insert breaks adjacent ordering). smtbmc must SAT.
  reg [3:0] _fvstep = 4'd0;
  always @(posedge clock) if (_fvstep != 4'hF) _fvstep <= _fvstep + 4'd1;
  always @* if (_fvstep == 4'd0) assume(clear);
  // NOTE: the monotone-insert assume present in assert_headsort_sorted.vh is REMOVED here.

  integer _tt, _ii;
  reg [AW-1:0] _sa, _sb;
  always @* begin
    if (_fvstep >= 4'd1) begin
      for (_tt = 0; _tt < N; _tt = _tt + 1) begin
        for (_ii = 0; _ii < Q-1; _ii = _ii + 1) begin
          if (_ii + 1 < count[_tt]) begin
            _sa = (rdptr[_tt] + _ii)     % Q;
            _sb = (rdptr[_tt] + _ii + 1) % Q;
            assert( mem[_tt][_sa][EW-1 -: KW] <= mem[_tt][_sb][EW-1 -: KW] );
          end
        end
      end
    end
  end
