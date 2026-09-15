(* A UART transmitter.

   idle(1) -> start(0) -> 8 data bits LSB first -> stop(1) -> idle
   Each period lasts `divisor` clock cycles.
   At 50 MHz, divisor 434 gives 115200 baud.

     dune exec ./uart/uart_tx.exe              simulate + print the frame
     dune exec ./uart/uart_tx.exe -- --verilog emit Verilog for the chip
*)

open Hardcaml
open Hardcaml.Signal

let rec bits_needed n = if n <= 1 then 1 else 1 + bits_needed (n / 2)

(* one-cycle pulse every `divisor` clocks *)
let baud_tick spec ~divisor =
  let w = bits_needed (divisor - 1) in
  let count =
    reg_fb spec ~enable:vdd ~width:w ~f:(fun c ->
      mux2 (c ==:. (divisor - 1)) (zero w) (c +:. 1))
  in
  count ==:. (divisor - 1)

let s_idle = 0 and s_start = 1 and s_data = 2 and s_stop = 3
let st n = of_int ~width:2 n

(* The transmitter itself. Returns the pin plus some internals for debugging. *)
let core ~divisor ~clock ~clear ~send ~data =
  let spec = Reg_spec.create ~clear () ~clock in
  let tick = baud_tick spec ~divisor in
  let state     = Always.Variable.reg spec ~enable:vdd ~width:2 in
  let bit_count = Always.Variable.reg spec ~enable:vdd ~width:3 in
  let shifter   = Always.Variable.reg spec ~enable:vdd ~width:8 in
  Always.(compile [
    when_ tick [
      switch state.value [
        st s_idle,  [ when_ send [ shifter <-- data
                                 ; state   <-- st s_start ] ];
        st s_start, [ bit_count <-- of_int ~width:3 7
                    ; state     <-- st s_data ];
        st s_data,  [ shifter <-- (gnd @: msbs shifter.value)
                    ; if_ (bit_count.value ==:. 0)
                        [ state     <-- st s_stop ]
                        [ bit_count <-- bit_count.value -:. 1 ] ];
        st s_stop,  [ state <-- st s_idle ];
      ]
    ]
  ]);
  let tx =
    mux state.value
      [ vdd                 (* idle  *)
      ; gnd                 (* start *)
      ; lsb shifter.value   (* data  *)
      ; vdd ]               (* stop  *)
  in
  (* busy is useful to the outside world: "don't give me a new byte yet" *)
  let busy = state.value <>:. s_idle in
  tx, busy, state.value, bit_count.value, shifter.value

let ports () =
  input "clock" 1, input "clear" 1, input "send" 1, input "data" 8

(* Full set of outputs, for simulation. *)
let create ~divisor () =
  let clock, clear, send, data = ports () in
  let tx, busy, state, bit_count, shifter = core ~divisor ~clock ~clear ~send ~data in
  Circuit.create_exn ~name:"uart_tx"
    [ output "tx" tx; output "busy" busy; output "state" state
    ; output "bit_count" bit_count; output "shifter" shifter ]

(* Trimmed down for synthesis: only what the chip actually needs. *)
let create_chip ~divisor () =
  let clock, clear, send, data = ports () in
  let tx, busy, _, _, _ = core ~divisor ~clock ~clear ~send ~data in
  Circuit.create_exn ~name:"uart_tx" [ output "tx" tx; output "busy" busy ]

let simulate () =
  let divisor = 4 in
  let byte = 0x41 in   (* 'A' *)
  let sim = Cyclesim.create (create ~divisor ()) in
  let waves, sim = Hardcaml_waveterm.Waveform.create sim in
  let clear = Cyclesim.in_port sim "clear" in
  let send  = Cyclesim.in_port sim "send" in
  let data  = Cyclesim.in_port sim "data" in
  let tx    = Cyclesim.out_port sim "tx" in
  clear := Bits.vdd; Cyclesim.cycle sim; clear := Bits.gnd;
  data := Bits.of_int ~width:8 byte;
  send := Bits.vdd;
  let seen = ref [] in
  let names = [ "start"; "bit 0"; "bit 1"; "bit 2"; "bit 3"
              ; "bit 4"; "bit 5"; "bit 6"; "bit 7"; "stop" ] in
  for _ = 1 to divisor do Cyclesim.cycle sim done;
  List.iter (fun _ ->
      for _ = 1 to divisor / 2 do Cyclesim.cycle sim done;
      seen := Bits.to_int !tx :: !seen;
      for _ = 1 to divisor - (divisor / 2) do Cyclesim.cycle sim done)
    names;
  let seen = List.rev !seen in
  Printf.printf "sending 0x%02X\n\n  period | what   | line | expected\n" byte;
  Printf.printf "  -------+--------+------+---------\n";
  List.iteri (fun i (name, v) ->
      let expect = if i = 0 then 0 else if i = 9 then 1
                   else (byte lsr (i - 1)) land 1 in
      Printf.printf "  %6d | %-6s |  %d   |    %d %s\n" (i+1) name v expect
        (if v = expect then "" else "  <-- MISMATCH"))
    (List.combine names seen);
  print_newline ();
  Hardcaml_waveterm.Waveform.print ~wave_width:0 ~display_height:20 waves

let () =
  if Array.exists (String.equal "--verilog") Sys.argv
  then Rtl.print Verilog (create_chip ~divisor:434 ())   (* 50MHz / 115200 *)
  else simulate ()
