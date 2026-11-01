(* minselect.ml -- a standalone, self-checking circuit that proves the PIFO's
   min-select (the headline novel block, architecture.md S5) is CORRECT: for all
   possible slot contents it returns the minimum key among the valid slots. The
   [combine]/tree-[reduce] here is identical to pifo.ml's. The output [ok] is a
   verification monitor; proving `ok == 1` for all inputs (combinational SAT)
   establishes min-select correctness -- stronger and more relevant than
   RTL-vs-netlist equivalence (which only says synthesis didn't change it).

     dune exec ./rtl/minselect.exe -- --verilog > minselect.v
     yosys -p "read_verilog minselect.v; proc; opt; sat -prove ok 1 -verify" *)

open Hardcaml
open Hardcaml.Signal

let n = 16
let w = 8
let idxw = 4

let create () =
  let valids = input "valids" n in
  let keys = input "keys" (n * w) in
  let key i = select keys ((i * w) + w - 1) (i * w) in
  let v i = bit valids i in

  (* identical to pifo.ml: a valid slot beats a non-valid one; among valid,
     smaller key wins; balanced-tree reduce. *)
  let combine (av, ak, ai) (bv, bk, bi) =
    let a_wins = av &: ((~: bv) |: (ak <=: bk)) in
    (mux2 a_wins av bv, mux2 a_wins ak bk, mux2 a_wins ai bi)
  in
  let best_valid, best_key, _best_idx =
    let rec reduce = function
      | [] -> (gnd, ones w, zero idxw)
      | [ x ] -> x
      | xs ->
        let rec pair = function a :: b :: tl -> combine a b :: pair tl | [ a ] -> [ a ] | [] -> [] in
        reduce (pair xs)
    in
    reduce (List.init n (fun i -> (v i, key i, of_int ~width:idxw i)))
  in

  let idxs = List.init n Fun.id in
  let any_valid = List.fold_left (fun acc i -> acc |: v i) gnd idxs in
  (* reference spec: best_key is <= every valid key, and equals some valid key *)
  let le_all = List.fold_left (fun acc i -> acc &: ((~: (v i)) |: (best_key <=: key i))) vdd idxs in
  let eq_some = List.fold_left (fun acc i -> acc |: (v i &: (best_key ==: key i))) gnd idxs in
  let ok = (best_valid ==: any_valid) &: ((~: any_valid) |: (le_all &: eq_some)) in

  Circuit.create_exn ~name:"minselect" [ output "ok" ok ]

let () =
  if Array.exists (String.equal "--verilog") Sys.argv
  then Rtl.print Verilog (create ())
  else print_endline "minselect -- run with --verilog"
