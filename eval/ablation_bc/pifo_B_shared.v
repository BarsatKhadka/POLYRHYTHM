// pifo_B_shared.v -- ABLATION B: per-thread independent due + multi-apply over a
// SHARED DYNAMIC 16-slot pool (any thread may hold up to 16 => shareable lookahead
// restored, unlike C's fixed 4/thread FIFOs), via per-thread linked-list FIFOs over a
// bitmap free pool. Monotone per-thread keys => list order == sorted. No global sort.
// Measures whether shareable-depth + zero-jitter is affordable vs C (fixed FIFO).
`default_nettype none
module pifo_B_shared #(
    parameter N=4, parameter D=16, parameter KW=32, parameter MW=16, parameter VW=16,
    parameter MDW=2, parameter KDW=2
)(
    input  wire clock, input wire clear, input wire run_en,
    input  wire [31:0] tb,
    input  wire insert, input wire [$clog2(N)-1:0] ins_tid,
    input  wire [KW-1:0] ins_key, input wire [MW-1:0] ins_mask,
    input  wire [VW-1:0] ins_values, input wire [MDW-1:0] ins_mode, input wire [KDW-1:0] ins_kind,
    output wire any_due, output wire [N-1:0] fire_mask_t,
    output wire [MW-1:0] fire_mask, output wire [VW-1:0] fire_values,
    output wire full
);
    localparam EW=KW+MW+VW+MDW+KDW;           // 68
    localparam PW=$clog2(D);                   // 4
    reg [EW-1:0] mem   [0:D-1];
    reg [PW-1:0] nextp [0:D-1];                // per-slot next pointer (per-thread list)
    reg [D-1:0]  used;                         // allocation bitmap (shared pool)
    reg [PW-1:0] head  [0:N-1];
    reg [PW-1:0] tail  [0:N-1];
    reg [PW:0]   cnt   [0:N-1];

    // per-thread head entry (shared pool => 1-of-D select per thread)
    wire [EW-1:0] he   [0:N-1];
    wire          hv   [0:N-1];
    wire [KW-1:0] hkey [0:N-1];
    wire [MW-1:0] hmask[0:N-1];
    wire [VW-1:0] hval [0:N-1];
    wire [KDW-1:0] hkind[0:N-1];
    wire          due  [0:N-1];
    genvar t;
    generate for (t=0;t<N;t=t+1) begin: HD
        assign he[t]    = mem[head[t]];
        assign hv[t]    = (cnt[t]!=0);
        assign hkey[t]  = he[t][EW-1 -: KW];
        assign hmask[t] = he[t][MW+VW+MDW+KDW-1 -: MW];
        assign hval[t]  = he[t][VW+MDW+KDW-1 -: VW];
        assign hkind[t] = he[t][KDW-1:0];
        assign due[t]   = hv[t] & run_en & ~((tb-hkey[t])>>(KW-1));
    end endgenerate

    // multi-apply (disjoint masks)
    reg [MW-1:0] fm; reg [VW-1:0] fv; reg [N-1:0] ft; integer k;
    always @* begin
        fm=0; fv=0; ft=0;
        for (k=0;k<N;k=k+1) if (due[k]) begin
            ft[k]=1'b1;
            if (hkind[k]==2'b00) begin fm=fm|hmask[k]; fv=fv|(hval[k]&hmask[k]); end
        end
    end
    assign fire_mask_t=ft; assign fire_mask=fm; assign fire_values=fv; assign any_due=|ft;
    assign full=&used;

    // free-slot priority encoder (alloc a free slot from the shared pool)
    reg [PW-1:0] freeslot; integer fj;
    always @* begin freeslot=0; for (fj=D-1;fj>=0;fj=fj-1) if(!used[fj]) freeslot=fj[PW-1:0]; end
    wire do_ins = insert & ~(&used);
    wire [EW-1:0] ins_entry = {ins_key,ins_mask,ins_values,ins_mode,ins_kind};

    integer j;
    always @(posedge clock) begin
        if (clear) begin
            used<=0;
            for (j=0;j<N;j=j+1) begin head[j]<=0; tail[j]<=0; cnt[j]<=0; end
        end else begin
            // pops: advance each due thread's list head, free its slot
            for (j=0;j<N;j=j+1) if (ft[j]) begin
                head[j]<=nextp[head[j]];
                used[head[j]]<=1'b0;
                cnt[j]<=cnt[j]-1 + ((do_ins && ins_tid==j[$clog2(N)-1:0])?1:0);
            end
            // insert: alloc freeslot, link to ins_tid's tail
            if (do_ins) begin
                mem[freeslot]<=ins_entry;
                used[freeslot]<=1'b1;
                if (cnt[ins_tid]==0 && !ft[ins_tid]) head[ins_tid]<=freeslot;
                else if (cnt[ins_tid]!=0) nextp[tail[ins_tid]]<=freeslot;
                tail[ins_tid]<=freeslot;
                if (!ft[ins_tid]) cnt[ins_tid]<=cnt[ins_tid]+1;
            end
        end
    end
endmodule
`default_nettype wire
