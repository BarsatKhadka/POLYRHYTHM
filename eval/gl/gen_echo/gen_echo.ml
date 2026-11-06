(* gen_echo.ml -- per-thread RECEIVE-and-echo firmware for the gate-level 4-thread receive
   proof. For a given owned pin P: loop { WAITPIN P==1 ; drive output P high ; WAITPIN P==0 ;
   drive output P low }. The thread READS its input pin P (ui_in[P], via its own edge/level
   sync + rxu[P]) and only advances if the input toggles -- so an echo on uo_out[P] that
   tracks ui_in[P] is proof the thread received. One pin per thread (in=ui_in[P], out=
   uo_out[P] are distinct wires), so no feedback. Loops REPS times then parks.
   usage: gen_echo <dir> <pin> [reps] *)
open Isa
let () =
  let dir = Sys.argv.(1) in
  let pin = int_of_string Sys.argv.(2) in
  let reps = if Array.length Sys.argv > 3 then int_of_string Sys.argv.(3) else 8 in
  let d = 2 in
  let prog = [|
    setc ~counter:0 reps;              (* 0: repeat count *)
    waitpin ~pin ~level:1;             (* 1: <- loop: wait input high *)
    set ~delay:d ~pin High;            (* 2: drive output high *)
    waitpin ~pin ~level:0;             (* 3: wait input low *)
    set ~delay:d ~pin Low;             (* 4: drive output low *)
    brnz ~counter:0 ~target:1;         (* 5: loop while reps left *)
    setc ~counter:1 1;                 (* 6: park *)
    brnz ~counter:1 ~target:6;         (* 7: park self *)
  |] in
  let oc = open_out (Filename.concat dir (Printf.sprintf "echo_pin%d.hex" pin)) in
  Array.iter (fun i -> Printf.fprintf oc "%08x\n" (Isa.encode i)) prog;
  close_out oc;
  Printf.printf "echo firmware for pin %d: %d words -> %s/echo_pin%d.hex\n"
    pin (Array.length prog) dir pin
