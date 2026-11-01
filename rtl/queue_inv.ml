(* queue_inv.ml -- the queue-control safety invariant, as RTL for k-induction.
   A guarded occupancy counter: push increments unless full, pop decrements
   unless empty. The invariant [ok] = (occ <= DEPTH) must hold for all time -- no
   overflow, no underflow/wrap -- which is the hardware half of the no-underrun
   theorem (agreement 4). Proven unbounded by temporal induction (yosys
   `sat -tempinduct`); the rate/schedulability half is test/sched. *)

open Hardcaml
open Hardcaml.Signal

let depth = 16
let w = 5  (* holds 0..31; invariant pins it to <= 16 *)

let create () =
  let clock = input "clock" 1 in
  let clear = input "clear" 1 in
  let push = input "push" 1 in
  let pop = input "pop" 1 in
  let spec = Reg_spec.create ~clear () ~clock in
  let occ = Always.Variable.reg spec ~enable:vdd ~width:w in
  let full = occ.value ==:. depth in
  let empty = occ.value ==:. 0 in
  let do_push = push &: (~:full) in
  let do_pop = pop &: (~:empty) in
  let inc = mux2 do_push (one w) (zero w) in
  let dec = mux2 do_pop (one w) (zero w) in
  Always.(compile [ occ <-- (occ.value +: inc -: dec) ]);
  let ok = occ.value <=:. depth in
  Circuit.create_exn ~name:"queue_inv" [ output "ok" ok; output "occ" occ.value ]

let () =
  if Array.exists (String.equal "--verilog") Sys.argv
  then Rtl.print Verilog (create ())
  else print_endline "queue_inv -- run with --verilog"
