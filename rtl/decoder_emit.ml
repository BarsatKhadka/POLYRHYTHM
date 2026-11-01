(* Emit the decoder (Make(Signal)) to Verilog -- proof that the same functor
   checked against Isa.decode is real RTL.  dune exec ./rtl/decoder_emit.exe -- --verilog *)
open Hardcaml

let () =
  if Array.exists (String.equal "--verilog") Sys.argv
  then Rtl.print Verilog (Decoder.circuit ())
  else print_endline "decoder_emit -- run with --verilog"
