  // ===== Property (1a): head == min over valid per-thread heads =====
  // head_key/head_valid/head_tid are the module's own outputs; hv[]/hkey[] are
  // its internal per-thread head signals. Purely combinational -> k-induction
  // discharges it at depth 1 (UNBOUNDED), i.e. the 4-wide compare tree is a
  // correct min for every reachable state.
  always @* begin
    // head_valid iff at least one thread FIFO is occupied
    a_hv_iff: assert(head_valid == (hv[0] | hv[1] | hv[2] | hv[3]));
    // head_key is <= every VALID per-thread head key (it is a lower bound = min)
    if (hv[0]) a_min0: assert(head_key <= hkey[0]);
    if (hv[1]) a_min1: assert(head_key <= hkey[1]);
    if (hv[2]) a_min2: assert(head_key <= hkey[2]);
    if (hv[3]) a_min3: assert(head_key <= hkey[3]);
    // head_key is ACHIEVED by some valid head (so it is exactly the min, not just a bound)
    if (head_valid)
      a_min_ach: assert( (hv[0] && head_key == hkey[0])
                       || (hv[1] && head_key == hkey[1])
                       || (hv[2] && head_key == hkey[2])
                       || (hv[3] && head_key == hkey[3]) );
  end

  // ===== Property (1c): ZERO-JITTER multi-apply =====
  // Every DUE head fires THIS SAME cycle (fire_mask_t[k] == due[k]); no due head
  // is ever skipped or delayed by another thread. Combinational -> UNBOUNDED.
  always @* begin
    a_zj0: assert(fire_mask_t[0] == due[0]);
    a_zj1: assert(fire_mask_t[1] == due[1]);
    a_zj2: assert(fire_mask_t[2] == due[2]);
    a_zj3: assert(fire_mask_t[3] == due[3]);
  end
