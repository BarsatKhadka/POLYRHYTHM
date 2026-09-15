(* Step 1 of the UART transmitter: the baud tick generator.

   A UART bit lasts a fixed number of clock cycles (434 at 50MHz / 115200 baud).
   This counts those cycles and raises `tick` high for exactly one cycle each
   time a bit period ends. Everything else in the UART moves only on a tick.

   Usage: dune exec ./uart/baud.exe *)

open Hardcaml
open Hardcaml.Signal

(* How many bits wide must a counter be to hold values up to n? *)
let rec bits_needed n = if n <= 1 then 1 else 1 + bits_needed (n / 2)

(* Count 0,1,2,...,divisor-1 then wrap. `tick` is high on the last count. *)
let baud_tick spec ~divisor =
  let w = bits_needed (divisor - 1) in
  let count =
    reg_fb spec ~enable:vdd ~width:w ~f:(fun c ->
      mux2 (c ==:. (divisor - 1))   (* reached the end? *)
        (zero w)                    (* yes -> back to 0 *)
        (c +:. 1))                  (* no  -> keep counting *)
  in
  let tick = count ==:. (divisor - 1) in
  count, tick

let create_circuit ~divisor () =
  let clock = input "clock" 1 in
  let clear = input "clear" 1 in
  let spec = Reg_spec.create ~clear () ~clock in
  let count, tick = baud_tick spec ~divisor in
  Circuit.create_exn ~name:"baud" [ output "count" count; output "tick" tick ]

let () =
  (* Use a small divisor so the waveform is readable. Real value: 434. *)
  let sim = Cyclesim.create (create_circuit ~divisor:8 ()) in
  let waves, sim = Hardcaml_waveterm.Waveform.create sim in
  let clear = Cyclesim.in_port sim "clear" in
  clear := Bits.vdd; Cyclesim.cycle sim; clear := Bits.gnd;
  for _ = 1 to 20 do Cyclesim.cycle sim done;
  Hardcaml_waveterm.Waveform.print ~wave_width:1 ~display_height:10 waves
