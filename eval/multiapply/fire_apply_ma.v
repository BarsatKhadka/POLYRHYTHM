// fire_apply_ma.v -- the NEW fire-path logic a multi-apply (zero-jitter) port adds.
// Given the 16 sorted cells' due-OUTPUT flags + masks + values (due computed a cycle
// ahead, like the existing precomputed `due`, so NOT on this path), produce the single
// union pin update applied in ONE cycle. Priority = higher cell index (later fire-time)
// wins on an overlapping pin (preserves the single-thread later-wins tie rule); across
// threads masks are disjoint so there is never a real conflict. This is exactly the
// combinational block the single-apply port ( (pins&~m)|(v&m) ) is replaced by, so its
// logic depth/area is the fire-path cost the harden must absorb. Synthesized standalone
// to sg13g2 to estimate that cost before committing to a full integration.
`default_nettype none
module fire_apply_ma (
    input  wire [15:0] old_pins,
    input  wire [15:0] due_out,          // due[i] & kind==OUTPUT, per cell (precomputed)
    input  wire [255:0] mask_flat,       // 16 x 16-bit mask
    input  wire [255:0] val_flat,        // 16 x 16-bit values
    output wire [15:0] new_pins
);
  wire [15:0] mask [0:15];
  wire [15:0] val  [0:15];
  genvar g;
  generate for (g=0; g<16; g=g+1) begin: unpack
    assign mask[g] = mask_flat[g*16 +: 16];
    assign val[g]  = val_flat [g*16 +: 16];
  end endgenerate

  // sequential override, low index -> high index, so the highest-index due cell wins.
  wire [15:0] acc [0:16];
  assign acc[0] = old_pins;
  generate for (g=0; g<16; g=g+1) begin: apply
    wire [15:0] m = due_out[g] ? mask[g] : 16'b0;
    assign acc[g+1] = (acc[g] & ~m) | (val[g] & m);
  end endgenerate
  assign new_pins = acc[16];
endmodule
`default_nettype wire
