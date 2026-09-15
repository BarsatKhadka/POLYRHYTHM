(* A shift register: the byte <-> bit translator.
   Load a byte, then push it out one bit per clock, LSB first (UART order).

   Usage: dune exec ./phase0/shifter.exe *)

open Hardcaml
open Hardcaml.Signal

let create_circuit () =
  let clock = input "clock" 1 in
  let clear = input "clear" 1 in
  let load  = input "load" 1 in   (* 1 = grab a new byte *)
  let data  = input "data" 8 in   (* the byte to grab *)
  let spec = Reg_spec.create ~clear () ~clock in
  (* Each cycle: either load a fresh byte, or shift everything right by one.
     Shifting right = drop bit 0 off the bottom, feed a 0 in at the top. *)
  let shifter =
    reg_fb spec ~enable:vdd ~width:8 ~f:(fun current ->
      mux2 load data (gnd @: msbs current))
  in
  (* Bit 0 is the one currently presented to the pin. *)
  let serial_out = lsb shifter in
  Circuit.create_exn ~name:"shifter"
    [ output "shifter" shifter; output "serial_out" serial_out ]

let () =
  let sim = Cyclesim.create (create_circuit ()) in
  let waves, sim = Hardcaml_waveterm.Waveform.create sim in
  let clear = Cyclesim.in_port sim "clear" in
  let load  = Cyclesim.in_port sim "load" in
  let data  = Cyclesim.in_port sim "data" in
  clear := Bits.vdd; Cyclesim.cycle sim; clear := Bits.gnd;
  (* load 0x4B = 0100_1011, then shift it all the way out *)
  data := Bits.of_int ~width:8 0x4B;
  load := Bits.vdd;  Cyclesim.cycle sim;
  load := Bits.gnd;
  for _ = 1 to 9 do Cyclesim.cycle sim done;
  Hardcaml_waveterm.Waveform.print ~wave_width:2 ~display_height:14 waves
