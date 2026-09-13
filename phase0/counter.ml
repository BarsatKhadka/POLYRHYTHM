(* Phase 0 of ROADMAP.md: prove the toolchain works end to end.
   Build an 8-bit counter, simulate it in OCaml, print the waveform,
   then emit Verilog -- the same path every later block will take to
   reach the Tiny Tapeout flow.

   Usage:
     dune exec ./phase0/counter.exe              (simulate, show waveform)
     dune exec ./phase0/counter.exe -- --verilog (emit Verilog on stdout)
*)

open Hardcaml
open Hardcaml.Signal

(* An 8-bit counter. Increments every cycle; clear resets it to zero. *)
let create_circuit () =
  let clock = input "clock" 1 in
  let clear = input "clear" 1 in
  let spec = Reg_spec.create ~clear () ~clock in
  let count = reg_fb spec ~enable:vdd ~width:8 ~f:(fun d -> d +:. 1) in
  Circuit.create_exn ~name:"counter" [ output "count" count ]

let simulate circuit =
  let sim = Cyclesim.create circuit in
  let waves, sim = Hardcaml_waveterm.Waveform.create sim in
  let clear = Cyclesim.in_port sim "clear" in
  (* Hold clear high for one cycle, then let it count. *)
  clear := Bits.vdd;
  Cyclesim.cycle sim;
  clear := Bits.gnd;
  for _ = 1 to 12 do
    Cyclesim.cycle sim
  done;
  Hardcaml_waveterm.Waveform.print ~wave_width:2 ~display_height:12 waves

let () =
  let circuit = create_circuit () in
  let emit_verilog = Array.exists (String.equal "--verilog") Sys.argv in
  if emit_verilog then Rtl.print Verilog circuit else simulate circuit
