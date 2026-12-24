// headmin_miter.v -- COMBINATIONAL miter for the PIFO head-sort property:
//   head_key == argmin { hkey[t] : hv[t] }   and   head_valid == |hv
//
// Purpose: produce a single bit-blastable combinational safety obligation so it
// can be exported to DIMACS CNF, solved by a DRAT-emitting SAT solver, and the
// UNSAT result INDEPENDENTLY PROOF-CHECKED by drat-trim (and cake_lpr if present).
// This is the proof-checking layer that closes the marcosash cake_lpr gap for
// this property. Additive, lives under formal/; does not touch frozen src/.
//
// DUT_* below is a VERBATIM transcription of the min-tree in
//   src/pifo_headsort.v  lines 113-125  (min2key function + v01/v23/k01/k23/
//   head_valid/head_key). It is auditable char-for-char against that source.
//
// SPEC is an INDEPENDENT characterization of argmin (membership + lower bound),
// NOT a second min implementation -- so the two sides cannot share a bug.
//
// `fail` is 1 iff the property is violated. We bit-blast with `fail` as the sole
// primary output; CNF is SAT iff `fail` can be 1. Property holds  <=>  UNSAT.

`default_nettype none
module headmin_miter (
    input  wire [3:0]  hv,     // per-thread head-valid  (= count[t]!=0 in the RTL)
    input  wire [31:0] hkey0,
    input  wire [31:0] hkey1,
    input  wire [31:0] hkey2,
    input  wire [31:0] hkey3,
    output wire        fail
);
    // ---- array view so the transcription matches src exactly ----
    wire [31:0] hkey [0:3];
    assign hkey[0] = hkey0;
    assign hkey[1] = hkey1;
    assign hkey[2] = hkey2;
    assign hkey[3] = hkey3;

    // ===================== DUT: verbatim from src/pifo_headsort.v:113-125 =====
    function [31:0] min2key; input [31:0] a; input [31:0] b; input va; input vb;
        begin
            if (!va) min2key = b;
            else if (!vb) min2key = a;
            else min2key = (a <= b) ? a : b;
        end
    endfunction
    wire v01 = hv[0] | hv[1];
    wire v23 = hv[2] | hv[3];
    wire [31:0] k01 = min2key(hkey[0], hkey[1], hv[0], hv[1]);
    wire [31:0] k23 = min2key(hkey[2], hkey[3], hv[2], hv[3]);
    wire        head_valid = v01 | v23;
    wire [31:0] head_key   = min2key(k01, k23, v01, v23);
    // =========================================================================

    // ===================== SPEC: independent argmin characterization =========
    wire any_valid = |hv;

    // membership: head_key equals the key of at least one VALID head
    wire member =
        (hv[0] & (head_key == hkey[0])) |
        (hv[1] & (head_key == hkey[1])) |
        (hv[2] & (head_key == hkey[2])) |
        (hv[3] & (head_key == hkey[3]));

    // lower bound: head_key is <= the key of EVERY valid head
    wire lower_bound =
        (~hv[0] | (head_key <= hkey[0])) &
        (~hv[1] | (head_key <= hkey[1])) &
        (~hv[2] | (head_key <= hkey[2])) &
        (~hv[3] | (head_key <= hkey[3]));

    // property: valid flag correct, and when valid, head_key is the argmin
    wire ok = (head_valid == any_valid) & (~any_valid | (member & lower_bound));
    // =========================================================================

    assign fail = ~ok;
endmodule
`default_nettype wire
