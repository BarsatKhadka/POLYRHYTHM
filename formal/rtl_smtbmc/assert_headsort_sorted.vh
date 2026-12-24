  // ===== Property (1a cont.): SORTED-PACKED per-thread FIFO, head==cell[0]==min =====
  // Each thread's FIFO holds that thread's appointments in NON-DECREASING key order
  // from rdptr forward, so its front (mem[t][rdptr[t]] == hkey[t]) is the min of the
  // FIFO. Combined with the min-tree (assert_headsort_min) this gives head==min globally.
  //
  // ASSUME (discharged elsewhere, not assumed away): per-thread inserts are MONOTONE
  // non-decreasing in key. This is exactly the TEMPO sequencer contract -- seq.ml `now`
  // only advances by delta>=0, so a thread enqueues fire-times in non-decreasing order
  // (see formal/pifo_sorted_z3.py / zero_jitter_multiapply_z3.py). Under that assumption
  // the sorted invariant is 1-step INDUCTIVE (prove UNBOUNDED with yosys-smtbmc -i).
  reg [AW-1:0] _tailp;
  reg [KW-1:0] _tailkey;
  always @* begin
    if (insert && count[ins_tid] != 0 && count[ins_tid] != Q) begin
      _tailp   = (wrptr[ins_tid] == 0) ? (Q-1) : (wrptr[ins_tid]-1);
      _tailkey = mem[ins_tid][_tailp][EW-1 -: KW];
      assume(ins_key >= _tailkey);                 // monotone enqueue into this thread
    end
  end

  // Formal reset harness: the sorted invariant holds from an EMPTY (reset) start,
  // not from an arbitrary free-init FIFO. _fvstep starts at 0 (FF init); clear is
  // assumed asserted at t0 so every FIFO is emptied, and the invariant is checked
  // from the next step onward. With this anchor the invariant is 1-step INDUCTIVE
  // (prove UNBOUNDED with -i); without it, BMC-from-reset gives a BOUNDED proof.
  reg [3:0] _fvstep = 4'd0;
  always @(posedge clock) if (_fvstep != 4'hF) _fvstep <= _fvstep + 4'd1;
  always @* if (_fvstep == 4'd0) assume(clear);

  integer _tt, _ii;
  reg [AW-1:0] _sa, _sb;
  always @* begin
    if (_fvstep >= 4'd1) begin
      for (_tt = 0; _tt < N; _tt = _tt + 1) begin
        // STRUCTURAL FIFO invariants (themselves inductive) -- needed so the monotone
        // assume (on mem[wrptr-1]) really targets the logical tail (rdptr+count-1).
        assert( count[_tt] <= Q );
        assert( wrptr[_tt] == ((rdptr[_tt] + count[_tt]) % Q) );
        // SORTED-PACKED: adjacent OCCUPIED entries are non-decreasing in key.
        for (_ii = 0; _ii < Q-1; _ii = _ii + 1) begin        // constant bound (Q=4)
          if (_ii + 1 < count[_tt]) begin
            _sa = (rdptr[_tt] + _ii)     % Q;
            _sb = (rdptr[_tt] + _ii + 1) % Q;
            assert( mem[_tt][_sa][EW-1 -: KW] <= mem[_tt][_sb][EW-1 -: KW] );
          end
        end
      end
    end
  end
