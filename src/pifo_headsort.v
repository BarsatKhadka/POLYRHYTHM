// pifo_headsort.v -- HEAD-SORT PIFO + 4-wide MULTI-APPLY (zero-jitter) scheduling fabric.
//
// World-class fab-ready variant: realises EXACT zero-jitter concurrency at a 4-wide
// (not 16-wide) apply, fixing the congestion wall the full-16 multi-apply hit (576k um2,
// DPL-0036). Grounded in the SIGCOMM-2016 line-rate PIFO hardware optimisation
// (Sivaraman et al.): because each TEMPO thread's appointment fire-times are MONOTONE
// non-decreasing (seq.ml: `now` only advances by delta>=0; confirmed), keep each thread's
// tail in a cheap FIFO and SORT ONLY THE 4 THREAD-HEADS. Global head = min over 4 heads.
//
// Multi-apply: owned-pin masks are disjoint across threads, so every DUE head fires the
// SAME cycle (4-wide union override) -> each thread's appointment fires exactly when due,
// never delayed by another thread. Zero jitter, proven sound in formal/zero_jitter_multiapply_z3.py.
//
// This module is the SCHEDULING FABRIC only (queue storage + head sort + multi-apply fire),
// measured for area against the single-port sorted-shift PIFO (125,342 um2) and the
// full-16 multi-apply (576k um2 engine, congests). Standalone + synthesizable.
`default_nettype none
module pifo_headsort #(
    parameter N   = 4,     // threads
    parameter Q   = 4,     // per-thread FIFO depth (N*Q = 16 total, matches shared depth)
    parameter KW  = 32,    // fire-time key
    parameter MW  = 16,    // pin mask
    parameter VW  = 16,    // pin values
    parameter MDW = 2,     // drive mode
    parameter KDW = 2      // appointment kind
) (
    input  wire                   clock,
    input  wire                   clear,
    input  wire                   run_en,      // gate firing to when the time base has started
    input  wire [31:0]            tb,          // time base ("now")
    // insert: one appointment for thread ins_tid this cycle
    input  wire                   insert,
    input  wire [$clog2(N)-1:0]   ins_tid,
    input  wire [KW-1:0]          ins_key,
    input  wire [MW-1:0]          ins_mask,
    input  wire [VW-1:0]          ins_values,
    input  wire [MDW-1:0]         ins_mode,
    input  wire [KDW-1:0]         ins_kind,
    // multi-apply fire outputs (combinational union of all due heads)
    output wire                   any_due,
    output wire [N-1:0]           fire_mask_t, // which threads fire this cycle
    output wire [MW-1:0]          fire_mask,   // union of due heads' masks (disjoint)
    output wire [VW-1:0]          fire_values, // union of due heads' values
    // global earliest head (min over the 4 heads) -- for late/next-due telemetry
    output wire                   head_valid,
    output wire [KW-1:0]          head_key,
    output wire [$clog2(N)-1:0]   head_tid,
    output wire [N-1:0]           admit_full   // per-thread FIFO full (backpressure)
);
    localparam EW = KW+MW+VW+MDW+KDW;          // packed entry width (68)
    localparam AW = (Q <= 1) ? 1 : $clog2(Q);

    // ---- N per-thread FIFOs (circular). Monotone keys => FIFO order == sorted. ----
    reg [EW-1:0] mem   [0:N-1][0:Q-1];
    reg [AW:0]   count [0:N-1];                // 0..Q
    reg [AW-1:0] rdptr [0:N-1];
    reg [AW-1:0] wrptr [0:N-1];

    // packed insert entry
    wire [EW-1:0] ins_entry = {ins_key, ins_mask, ins_values, ins_mode, ins_kind};

    // per-thread head (FIFO front) = that thread's earliest appointment
    wire [EW-1:0] head_e   [0:N-1];
    wire          hv       [0:N-1];
    wire [KW-1:0] hkey     [0:N-1];
    wire [MW-1:0] hmask    [0:N-1];
    wire [VW-1:0] hvalues  [0:N-1];
    wire [KDW-1:0] hkind   [0:N-1];
    wire          due      [0:N-1];

    genvar t;
    generate
        for (t = 0; t < N; t = t + 1) begin : HEADS
            assign head_e[t]  = mem[t][rdptr[t]];
            assign hv[t]      = (count[t] != 0);
            assign hkey[t]    = head_e[t][EW-1 -: KW];
            assign hmask[t]   = head_e[t][MW+VW+MDW+KDW-1 -: MW];
            assign hvalues[t] = head_e[t][VW+MDW+KDW-1 -: VW];
            assign hkind[t]   = head_e[t][KDW-1:0];
            // due: head valid AND time base has reached its key (wrap-safe serial compare)
            assign due[t]     = hv[t] & run_en & ~((tb - hkey[t]) >> (KW-1));  // tb>=hkey (wrap-safe), gated by run
            assign admit_full[t] = (count[t] == Q);
        end
    endgenerate

    // ---- MULTI-APPLY: union of all due heads (disjoint masks => OR is sound) ----
    // 4-wide, not 16-wide: this is the whole point -- cheap union, zero jitter.
    reg [MW-1:0] fmask_c;
    reg [VW-1:0] fval_c;
    reg [N-1:0]  fire_t_c;
    integer k;
    always @* begin
        fmask_c  = {MW{1'b0}};
        fval_c   = {VW{1'b0}};
        fire_t_c = {N{1'b0}};
        for (k = 0; k < N; k = k + 1) begin
            if (due[k]) begin
                fire_t_c[k] = 1'b1;                 // due head always pops (advances its FIFO)
                if (hkind[k] == 2'b00) begin        // only OUTPUT heads drive pins
                    fmask_c = fmask_c | hmask[k];
                    fval_c  = fval_c  | (hvalues[k] & hmask[k]);
                end
            end
        end
    end
    assign fire_mask_t = fire_t_c;
    assign fire_mask   = fmask_c;
    assign fire_values = fval_c;
    assign any_due     = |fire_t_c;

    // ---- global earliest head: min over the (valid) 4 heads (tiny compare tree) ----
    // pairwise reduce; used for late-flag / next-due telemetry, NOT on the fire path.
    function [KW-1:0] min2key; input [KW-1:0] a; input [KW-1:0] b; input va; input vb;
        begin
            if (!va) min2key = b;
            else if (!vb) min2key = a;
            else min2key = (a <= b) ? a : b;
        end
    endfunction
    wire v01 = hv[0] | hv[1];
    wire v23 = hv[2] | hv[3];
    wire [KW-1:0] k01 = min2key(hkey[0], hkey[1], hv[0], hv[1]);
    wire [KW-1:0] k23 = min2key(hkey[2], hkey[3], hv[2], hv[3]);
    assign head_valid = v01 | v23;
    assign head_key   = min2key(k01, k23, v01, v23);
    // head_tid: lowest-index thread holding the global-min key (telemetry only)
    assign head_tid = (hv[0] & (hkey[0]==head_key)) ? 2'd0 :
                      (hv[1] & (hkey[1]==head_key)) ? 2'd1 :
                      (hv[2] & (hkey[2]==head_key)) ? 2'd2 : 2'd3;

    // ---- next-state: enqueue to ins_tid's FIFO; pop every due thread's FIFO ----
    integer j;
    always @(posedge clock) begin
        if (clear) begin
            for (j = 0; j < N; j = j + 1) begin
                count[j] <= 0; rdptr[j] <= 0; wrptr[j] <= 0;
            end
        end else begin
            // insert (admitted iff that thread's FIFO not full)
            if (insert && count[ins_tid] != Q) begin
                mem[ins_tid][wrptr[ins_tid]] <= ins_entry;
                wrptr[ins_tid] <= (wrptr[ins_tid] == Q-1) ? 0 : wrptr[ins_tid] + 1;
            end
            // multi-apply pops: advance every due thread's FIFO this cycle (zero jitter)
            for (j = 0; j < N; j = j + 1) begin
                if (fire_t_c[j]) begin
                    rdptr[j] <= (rdptr[j] == Q-1) ? 0 : rdptr[j] + 1;
                end
            end
            // count update per thread: +insert(to j) -fire(j)
            for (j = 0; j < N; j = j + 1) begin
                case ({ (insert && ins_tid==j[$clog2(N)-1:0] && count[j]!=Q), fire_t_c[j] })
                    2'b10: count[j] <= count[j] + 1;
                    2'b01: count[j] <= count[j] - 1;
                    default: count[j] <= count[j];  // 00 or 11 (net zero)
                endcase
            end
        end
    end
endmodule
`default_nettype wire
