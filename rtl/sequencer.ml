(* Emit the sequencer (now defined in lib/seq) to Verilog.
   dune exec ./rtl/sequencer.exe -- --verilog *)
open Hardcaml

let () =
  if Array.exists (String.equal "--3ph") Sys.argv
  then Rtl.print Verilog (Seq.create ~fetch_phases:3 ())
  else if Array.exists (String.equal "--verilog") Sys.argv
  then Rtl.print Verilog (Seq.create ())
  else print_endline "sequencer -- run with --verilog (2-phase) or --3ph (3-phase)"
