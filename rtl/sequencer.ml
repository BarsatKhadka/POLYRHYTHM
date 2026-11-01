(* Emit the sequencer (now defined in lib/seq) to Verilog.
   dune exec ./rtl/sequencer.exe -- --verilog *)
open Hardcaml

let () =
  if Array.exists (String.equal "--verilog") Sys.argv
  then Rtl.print Verilog (Seq.create ())
  else print_endline "sequencer -- run with --verilog"
