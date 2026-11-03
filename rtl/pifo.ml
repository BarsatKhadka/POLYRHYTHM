(* pifo.ml -- the appointment queue as a PIFO (push-in first-out priority queue)
   keyed on absolute fire-time. N=16; pop returns the earliest fire-time.

   TIMING REDESIGN (slow-corner closure): this is now a SORTED SHIFT-REGISTER PIFO,
   replacing the previous parallel min-select tree. The routed slow corner was limited by
   the 32-bit `tb - head_key` subtract IN SERIES with a 4-level 16-way min-select tree +
   payload mux (all top-20 worst-slack endpoints were the registered head payload). A
   sorted shift-register keeps the cells ordered ascending by key with valids packed at low
   indices, so:
     - cell.(0) is ALWAYS the minimum (the head) -- no tree, no eff_valid pop-mask, no 16:1
       payload mux on the critical path;
     - pop = shift every cell down by one (O(1), one mux layer);
     - insert = a PARALLEL compare-and-shift into sorted position (each cell does ONE key
       compare `cell.key <= ins_key` + a local mux -- depth ~1 compare vs the old 4 levels).
   The head read is a plain register, so the SoC fire path is `tb - cell0.key -> fire ->
   pop(shift)`, and the deep min-select tree is gone. Same external contract (head = min,
   ties by issue order, occupancy exact); verified by the 20k-op differential + mutation.

   Emit Verilog, then synthesise:
     dune exec ./rtl/pifo.exe -- --verilog > pifo.v *)

open Hardcaml
open Hardcaml.Signal

let depth = 16
let kw = 32   (* fire-time key width: 32-bit wrap-safe horizon 2^31 ticks (~43 s @50 MHz) *)
let mw = 16   (* A2 pin mask: one bit per drivable pin *)
let vw = 16   (* A2 per-pin target values *)
let mdw = 2   (* A2 drive mode: 00 DRIVE / 10 HIZ *)
let kdw = 2   (* A3 appointment kind: 00 OUTPUT / 01 SAMPLE *)

let create () =
  let clock      = input "clock" 1 in
  let clear      = input "clear" 1 in
  let insert     = input "insert" 1 in
  let ins_key    = input "ins_key" kw in
  let ins_mask   = input "ins_mask" mw in
  let ins_values = input "ins_values" vw in
  let ins_mode   = input "ins_mode" mdw in
  let ins_kind   = input "ins_kind" kdw in
  let pop        = input "pop" 1 in
  let spec = Reg_spec.create ~clear () ~clock in

  (* sorted cells: ascending key, valids packed at low indices, cell.(0) = min = head *)
  let valid   = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:1) in
  let key     = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:kw) in
  let maskr   = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:mw) in
  let valuesr = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:vw) in
  let moder   = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:mdw) in
  let kindr   = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:kdw) in
  let gv arr i = (arr.(i) : Always.Variable.t).value in

  (* --- step 1: POP shifts every cell down by one. shifted.(i) = pop ? cell.(i+1) : cell.(i)
     The vacated top cell (i = depth-1) shifts in an INVALID entry on pop. --- *)
  let sh_v i =
    if i = depth - 1 then mux2 pop gnd (gv valid i)
    else mux2 pop (gv valid (i + 1)) (gv valid i)
  in
  let sh arr i =
    if i = depth - 1 then gv arr i           (* value don't-care: its valid is 0 on pop *)
    else mux2 pop (gv arr (i + 1)) (gv arr i)
  in

  (* --- step 2: INSERT ins_* into the (still-sorted) shifted array at its ascending-key
     position. `before i` = shifted cell i is valid AND its key <= ins_key, i.e. it stays put
     (ties: an existing equal key stays BEFORE the new one -> issue-order tie-break). The new
     element lands at the first position p where `before` is false; cells above p shift up. --- *)
  let before i = (sh_v i) &: ((sh key i) <=: ins_key) in
  let at_pos i =                              (* i == p : this cell takes the NEW element *)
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

  let stmts =
    List.concat
      (List.init depth (fun i ->
           Always.[
             valid.(i)   <-- nc_v i;
             key.(i)     <-- nc key ins_key i;
             maskr.(i)   <-- nc maskr ins_mask i;
             valuesr.(i) <-- nc valuesr ins_values i;
             moder.(i)   <-- nc moder ins_mode i;
             kindr.(i)   <-- nc kindr ins_kind i;
           ]))
  in
  Always.compile stmts;

  (* head = cell.(0) (always the min). free_found iff the top cell is empty (packed-low
     invariant). any_valid = OR of all valids. *)
  (* packed invariant (proven in pifo_sorted_z3): cell[0] valid iff the queue is non-empty,
     so any_valid is just valid[0] -- not a 16-way OR reduction (removes the slow nor4 that
     left residual max-slew violations; no behaviour change). *)
  let any_valid  = gv valid 0 in
  let free_found = ~: (gv valid (depth - 1)) in

  Circuit.create_exn ~name:"pifo"
    [ output "head_valid" (gv valid 0)
    ; output "head_key" (gv key 0)
    ; output "head_mask" (gv maskr 0)
    ; output "head_values" (gv valuesr 0)
    ; output "head_mode" (gv moder 0)
    ; output "head_kind" (gv kindr 0)
    ; output "any_valid" any_valid
    ; output "free_found" free_found
    (* NEXT head (combinational nc of cell 0): what cell[0] WILL be next cycle. Lets the SoC
       precompute `due` one cycle ahead (tb+1 >= next_head_key), taking the 32-bit subtract OFF
       the fire path -- the sole remaining slow-corner logic-depth limiter. *)
    ; output "next_head_key" (nc key ins_key 0)
    ; output "next_head_valid" (nc_v 0) ]

let () =
  if Array.exists (String.equal "--verilog") Sys.argv
  then Rtl.print Verilog (create ())
  else print_endline "pifo -- run with --verilog to emit Verilog"
