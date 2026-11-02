(* pifo.ml -- the appointment queue as a PIFO (push-in first-out priority queue)
   keyed on absolute fire-time. N=16; pop returns the earliest fire-time via a
   parallel min-select tree; insert fills the first free slot. This is the
   headline novel block (framework.md / architecture.md S5): it turns the FIFO
   into a time-ordered scheduler (out-of-order insert, multi-channel merge).

   The point of this file is a real Tiny-Tapeout area/timing number for the new
   block. Emit Verilog, then synthesise:
     dune exec ./rtl/pifo.exe -- --verilog > pifo.v *)

open Hardcaml
open Hardcaml.Signal

let depth = 16
let kw = 32   (* fire-time key width: 32-bit for a wrap-safe horizon of 2^31 ticks
                 (~43 s @50 MHz), so a 20 ms servo frame / full DMX universe fits
                 without the 16-bit wrap (A1; formal/wrap_safe_time_z3.py) *)
let mw = 16   (* A2 pin mask: one bit per drivable pin (uo[7:0] @ uio[7:0]) *)
let vw = 16   (* A2 per-pin target values, aligned with the mask *)
let mdw = 2   (* A2 drive mode: 00 DRIVE / 10 HIZ (release masked uio_oe) *)
let kdw = 2   (* A3 appointment kind: 00 OUTPUT (drive) / 01 SAMPLE (capture pins) *)
let idxw = 4  (* clog2 depth *)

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

  (* A2: the queue payload widens from (pin,val)=6 bits to
     (mask,values,mode)=34 bits/entry. The key, compare tree, insert/pop and
     free-slot logic are UNCHANGED -- they only ever look at the key + valid. *)
  let valid   = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:1) in
  let key     = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:kw) in
  let maskr   = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:mw) in
  let valuesr = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:vw) in
  let moder   = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:mdw) in
  let kindr   = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:kdw) in

  (* PIPELINED HEAD (timing fix): the min-select tree + payload mux are the critical
     path (flop->tree->mux->fire->masked-write); at 50 MHz the routed typ path sat at
     WNS 0.00 and the slow corner blew to -20 ns. We register the head SNAPSHOT so the
     tree/mux sit between registers, halving the combinational depth. The popped slot
     is masked out of the tree the SAME cycle (eff_valid below) so the registered head
     is never stale -> no double-fire, no drop. Head is valid one cycle after an
     insert; for appointments queued ahead of their fire-time (the norm) this is
     invisible, and tb-relative timing is unchanged. *)
  let head_valid_r  = Always.Variable.reg spec ~enable:vdd ~width:1 in
  let head_key_r    = Always.Variable.reg spec ~enable:vdd ~width:kw in
  let head_idx_r    = Always.Variable.reg spec ~enable:vdd ~width:idxw in
  let head_mask_r   = Always.Variable.reg spec ~enable:vdd ~width:mw in
  let head_values_r = Always.Variable.reg spec ~enable:vdd ~width:vw in
  let head_mode_r   = Always.Variable.reg spec ~enable:vdd ~width:mdw in
  let head_kind_r   = Always.Variable.reg spec ~enable:vdd ~width:kdw in

  let cidx i = of_int ~width:idxw i in
  (* the slot being popped this cycle is removed from the tree immediately, so the
     next registered head reflects the post-pop queue. *)
  let eff_valid i = valid.(i).value &: (~: (pop &: head_valid_r.value &: (head_idx_r.value ==:. i))) in

  (* min-key among valid slots. A valid slot beats a non-valid one; among valid,
     smaller fire-time wins. Reduced as a BALANCED TREE (depth log2 N = 4), not a
     linear chain -- the linear fold synthesised to a ~23 ns ripple that missed
     50 MHz; the tree keeps the comparator depth at 4. *)
  let combine (av, ak, ai) (bv, bk, bi) =
    let a_wins = av &: ((~: bv) |: (ak <=: bk)) in
    (mux2 a_wins av bv, mux2 a_wins ak bk, mux2 a_wins ai bi)
  in
  let best_valid, best_key, best_idx =
    let rec reduce = function
      | [] -> (gnd, ones kw, zero idxw)
      | [ x ] -> x
      | xs ->
        let rec pair = function
          | a :: b :: tl -> combine a b :: pair tl
          | [ a ] -> [ a ]
          | [] -> []
        in
        reduce (pair xs)
    in
    reduce (List.init depth (fun i -> (eff_valid i, key.(i).value, cidx i)))
  in

  let any_valid =
    Array.fold_left (fun acc (r : Always.Variable.t) -> acc |: r.value) gnd valid in
  (* combinational best payload at best_idx -- registered into the head snapshot below *)
  let best_mask   = mux best_idx (Array.to_list (Array.map (fun (r : Always.Variable.t) -> r.value) maskr)) in
  let best_values = mux best_idx (Array.to_list (Array.map (fun (r : Always.Variable.t) -> r.value) valuesr)) in
  let best_mode   = mux best_idx (Array.to_list (Array.map (fun (r : Always.Variable.t) -> r.value) moder)) in
  let best_kind   = mux best_idx (Array.to_list (Array.map (fun (r : Always.Variable.t) -> r.value) kindr)) in
  (* registered head outputs (the pipeline stage) *)
  let head_valid  = head_valid_r.value in
  let head_key    = head_key_r.value in
  let head_mask   = head_mask_r.value in
  let head_values = head_values_r.value in
  let head_mode   = head_mode_r.value in
  let head_kind   = head_kind_r.value in

  (* first free slot (lowest index with valid=0) *)
  let free_found, free_idx =
    let rec go i acc =
      if i = depth then acc
      else begin
        let ff, fi = acc in
        let this = ~: (valid.(i).value) in
        go (i + 1) (ff |: this, mux2 ff fi (mux2 this (cidx i) fi))
      end
    in
    go 0 (gnd, zero idxw)
  in

  let stmts =
    Always.[
      (* pipeline register: latch the combinational best as the head snapshot *)
      head_valid_r  <-- best_valid;
      head_key_r    <-- best_key;
      head_idx_r    <-- best_idx;
      head_mask_r   <-- best_mask;
      head_values_r <-- best_values;
      head_mode_r   <-- best_mode;
      head_kind_r   <-- best_kind;
    ]
    @ List.concat
      (List.init depth (fun i ->
           Always.[
             (* pop clears the REGISTERED head's slot (the one that fired) *)
             if_ (pop &: head_valid_r.value &: (head_idx_r.value ==:. i)) [ valid.(i) <-- gnd ] [];
             if_ (insert &: free_found &: (free_idx ==:. i))
               [ valid.(i)   <-- vdd;
                 key.(i)     <-- ins_key;
                 maskr.(i)   <-- ins_mask;
                 valuesr.(i) <-- ins_values;
                 moder.(i)   <-- ins_mode;
                 kindr.(i)   <-- ins_kind ]
               [];
           ]))
  in
  Always.compile stmts;

  Circuit.create_exn ~name:"pifo"
    [ output "head_valid" head_valid
    ; output "head_key" head_key
    ; output "head_mask" head_mask
    ; output "head_values" head_values
    ; output "head_mode" head_mode
    ; output "head_kind" head_kind
    ; output "any_valid" any_valid
    ; output "free_found" free_found ]

let () =
  if Array.exists (String.equal "--verilog") Sys.argv
  then Rtl.print Verilog (create ())
  else print_endline "pifo -- run with --verilog to emit Verilog"
