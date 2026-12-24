(* pifo_ma.ml -- MULTI-APPLY (zero-jitter) variant of the sorted shift-register PIFO.
   New module `pifo_ma`; the single-thread submission's pifo.ml / src/pifo.v are untouched.

   Difference from pifo.ml: instead of a single fire port (pop one head/cycle -> bounded
   QF=13-cycle cross-thread jitter), this pops the ENTIRE contiguous DUE PREFIX in one cycle
   and exposes the UNION masked write of all due OUTPUT cells (priority = higher index =
   later fire-time wins on an overlapping pin; across disjoint-owned threads there is no
   overlap, so each thread's owned pins update at EXACTLY its due cycle -> zero cross-thread
   jitter; proven sound in formal/zero_jitter_multiapply_z3.py).

   Keeping the fire path short: per-cell `due` is REGISTERED from tb_next (the 16 key-vs-time
   compares feed the due flops with a full cycle of setup, NOT the fire path -- exactly the
   precomputed-`due` trick pe_soc.v already uses for the single head, generalized to 16 cells).
   The fire path is then: registered due + registered cell payloads -> union override
   (fire_apply, ~1.66 ns) -> pins; and the prefix multi-shift is next-state logic (setup to
   the cell flops), off the fire output path.

   Emit:  dune exec ./rtl/pifo_ma.exe -- --verilog > src/pifo_ma.v *)

open Hardcaml
open Hardcaml.Signal

let depth = 16
let kw = 32
let mw = 16
let vw = 16
let mdw = 2
let kdw = 2

let create () =
  let clock      = input "clock" 1 in
  let clear      = input "clear" 1 in
  let insert     = input "insert" 1 in
  let ins_key    = input "ins_key" kw in
  let ins_mask   = input "ins_mask" mw in
  let ins_values = input "ins_values" vw in
  let ins_mode   = input "ins_mode" mdw in
  let ins_kind   = input "ins_kind" kdw in
  let tb_next    = input "tb_next" kw in     (* NEW: SoC's tb+1, for registered per-cell due *)
  let fire       = input "fire" 1 in         (* SoC: started & any_due; gates the prefix-pop *)
  let spec = Reg_spec.create ~clear () ~clock in

  let valid   = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:1) in
  let key     = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:kw) in
  let maskr   = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:mw) in
  let valuesr = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:vw) in
  let moder   = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:mdw) in
  let kindr   = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:kdw) in
  (* per-cell registered due: cell i (as it will be NEXT cycle) is due at tb_next *)
  let duer    = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:1) in
  let gv arr i = (arr.(i) : Always.Variable.t).value in

  (* number of leading due cells this cycle (due is a contiguous prefix: valids packed low,
     keys ascending). k = popcount(due) when firing, else 0 -> shift amount. *)
  let kbits = Signal.num_bits_to_represent depth in
  let due_count =
    let s = ref (zero kbits) in
    for i = 0 to depth - 1 do s := !s +: uresize (gv duer i) kbits done;
    !s
  in
  let k = mux2 fire due_count (zero kbits) in

  (* --- POP = shift DOWN by k (remove the due prefix). shifted.(i) = cell.(i+k), invalid if
     i+k >= depth. Implemented as a mux of [cell i; cell i+1; ...; cell depth-1; pad...] by k. --- *)
  let shifted_v i =
    let cases = ref [] in
    for j = depth - 1 downto i do cases := (gv valid j) :: !cases done;
    (* pad for k values that would reach beyond depth-1 (-> invalid) *)
    for _ = 0 to i do cases := !cases @ [gnd] done;
    mux k !cases
  in
  let shifted arr i =
    let cases = ref [] in
    for j = depth - 1 downto i do cases := (gv arr j) :: !cases done;
    let w = width (gv arr i) in
    for _ = 0 to i do cases := !cases @ [zero w] done;
    mux k !cases
  in
  let sh_v i = shifted_v i in
  let sh arr i = shifted arr i in

  (* --- INSERT into the shifted (still sorted) array, same logic as pifo.ml --- *)
  let before i = (sh_v i) &: ((sh key i) <=: ins_key) in
  let at_pos i =
    if i = 0 then ~: (before 0)
    else (~: (before i)) &: (before (i - 1))
  in
  let nc_v i =
    mux2 insert
      (mux2 (before i) (sh_v i)
         (mux2 (at_pos i) vdd (if i = 0 then sh_v i else sh_v (i - 1))))
      (sh_v i)
  in
  let nc arr insval i =
    mux2 insert
      (mux2 (before i) (sh arr i)
         (mux2 (at_pos i) insval (if i = 0 then sh arr i else sh arr (i - 1))))
      (sh arr i)
  in

  (* next-cycle due for cell i: it will be valid AND tb_next >= its next key (wrap-safe ge) *)
  let nkey i = nc key ins_key i in
  let ge_tbnext k' = ~: (msb (tb_next -: k')) in
  let nc_due i = (nc_v i) &: (ge_tbnext (nkey i)) in

  let stmts =
    List.concat
      (List.init depth (fun i ->
           Always.[
             valid.(i)   <-- nc_v i;
             key.(i)     <-- nkey i;
             maskr.(i)   <-- nc maskr ins_mask i;
             valuesr.(i) <-- nc valuesr ins_values i;
             moder.(i)   <-- nc moder ins_mode i;
             kindr.(i)   <-- nc kindr ins_kind i;
             duer.(i)    <-- nc_due i;
           ]))
  in
  Always.compile stmts;

  (* --- UNION APPLY over the due OUTPUT cells (kind==00), priority: higher i wins. Registered
     due + registered payloads -> this combinational override is the only new fire-path logic. --- *)
  let is_out i = (gv kindr i) ==:. 0 in
  let fire_cell i = (gv duer i) &: (is_out i) in
  let acc_mask = ref (zero mw) and acc_val = ref (zero vw) in
  let acc_oeset = ref (zero 8) and acc_oeclr = ref (zero 8) in
  for i = 0 to depth - 1 do
    let m = mux2 (fire_cell i) (gv maskr i) (zero mw) in
    acc_mask := !acc_mask |: m;
    acc_val  := (!acc_val &: (~: m)) |: ((gv valuesr i) &: m);
    (* HiZ mode (10) on the upper (uio) mask bits -> clear oe; else set oe *)
    let mu = m.:[15, 8] in
    let hiz = (gv moder i) ==:. 2 in
    acc_oeclr := !acc_oeclr |: (mux2 hiz mu (zero 8));
    acc_oeset := !acc_oeset |: (mux2 hiz (zero 8) mu)
  done;
  let any_due =
    let s = ref gnd in for i = 0 to depth - 1 do s := !s |: (gv duer i) done; !s
  in
  (* lowest-index due SAMPLE cell (kind==01) for the single-per-cycle RX capture path *)
  let is_samp i = (gv kindr i) ==:. 1 in
  let samp_fire i = (gv duer i) &: (is_samp i) in

  let any_valid  = gv valid 0 in
  let free_found = ~: (gv valid (depth - 1)) in

  Circuit.create_exn ~name:"pifo_ma"
    [ output "head_valid" (gv valid 0)
    ; output "head_key" (gv key 0)
    ; output "head_mask" (gv maskr 0)
    ; output "head_values" (gv valuesr 0)
    ; output "head_mode" (gv moder 0)
    ; output "head_kind" (gv kindr 0)
    ; output "any_valid" any_valid
    ; output "free_found" free_found
    ; output "any_due" any_due
    (* union OUTPUT write applied in ONE cycle (zero cross-thread jitter) *)
    ; output "fire_mask" !acc_mask
    ; output "fire_values" !acc_val
    ; output "fire_oe_set" !acc_oeset
    ; output "fire_oe_clr" !acc_oeclr
    (* one SAMPLE capture/cycle: lowest-index due SAMPLE cell *)
    ; output "samp_fire" (samp_fire 0)
    ; output "samp_mask" (gv maskr 0) ]

let () =
  if Array.exists (String.equal "--verilog") Sys.argv
  then Rtl.print Verilog (create ())
  else print_endline "pifo_ma -- run with --verilog to emit Verilog"
