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
let pw = 4    (* pin *)
let vw = 2    (* value: 0/1/Z *)
let idxw = 4  (* clog2 depth *)

let create () =
  let clock   = input "clock" 1 in
  let clear   = input "clear" 1 in
  let insert  = input "insert" 1 in
  let ins_key = input "ins_key" kw in
  let ins_pin = input "ins_pin" pw in
  let ins_val = input "ins_val" vw in
  let pop     = input "pop" 1 in
  let spec = Reg_spec.create ~clear () ~clock in

  let valid = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:1) in
  let key   = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:kw) in
  let pinr  = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:pw) in
  let valr  = Array.init depth (fun _ -> Always.Variable.reg spec ~enable:vdd ~width:vw) in

  let cidx i = of_int ~width:idxw i in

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
    reduce (List.init depth (fun i -> (valid.(i).value, key.(i).value, cidx i)))
  in

  let any_valid =
    Array.fold_left (fun acc (r : Always.Variable.t) -> acc |: r.value) gnd valid in
  let head_pin = mux best_idx (Array.to_list (Array.map (fun (r : Always.Variable.t) -> r.value) pinr)) in
  let head_val = mux best_idx (Array.to_list (Array.map (fun (r : Always.Variable.t) -> r.value) valr)) in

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
    List.concat
      (List.init depth (fun i ->
           Always.[
             if_ (pop &: best_valid &: (best_idx ==:. i)) [ valid.(i) <-- gnd ] [];
             if_ (insert &: free_found &: (free_idx ==:. i))
               [ valid.(i) <-- vdd;
                 key.(i)   <-- ins_key;
                 pinr.(i)  <-- ins_pin;
                 valr.(i)  <-- ins_val ]
               [];
           ]))
  in
  Always.compile stmts;

  Circuit.create_exn ~name:"pifo"
    [ output "head_valid" best_valid
    ; output "head_key" best_key
    ; output "head_pin" head_pin
    ; output "head_val" head_val
    ; output "any_valid" any_valid
    ; output "free_found" free_found ]

let () =
  if Array.exists (String.equal "--verilog") Sys.argv
  then Rtl.print Verilog (create ())
  else print_endline "pifo -- run with --verilog to emit Verilog"
