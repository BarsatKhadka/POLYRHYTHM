(* gen_vectors.ml -- E15 netlist-arm vector generator.

   Generates N random, terminating, input-independent programs (the same class
   the test/fuzz differential uses) and, for each, writes:
     - rom_<k>.hex : the 32-bit instruction words, one hex word per line, for
       $readmemh into the gate-netlist testbench (tb_netlist.v);
     - exp_<k>.txt : the emulator-golden appointment stream, one "delta pin
       value" per line (or the single token SKIP if the emulator does not
       terminate within its step cap).
   It also writes manifest.txt ("<k> <romlen>" per line) and prints the
   straight-line opcode coverage.

   The gate netlist (yosys synth of lib/seq) is then driven by tb_netlist.v in
   lockstep PC-feedback and its emitted appointment stream is diffed against
   exp_<k>.txt by run_netlist.sh. Agreement over the random corpus is the
   "netlist == emulator" arm the Hardcaml-Cyclesim arm (test/fuzz) cannot give:
   it exercises the actual synthesized logic gates, not the behavioral model. *)

open Isa

let rand_value () = match Random.int 3 with 0 -> Low | 1 -> High | _ -> HiZ
let rand_pin () = Random.int 16
let rand_delay () = 1 + Random.int 60

let rand_straight () =
  match Random.int 4 with
  | 0 -> load (Random.int 0x10000)
  | 1 -> set ~pin:(rand_pin ()) ~delay:(rand_delay ()) (rand_value ())
  | 2 -> shift ~pin:(rand_pin ()) ~delay:(rand_delay ()) ()
  | _ -> if Random.int 2 = 0 then set_cfg ~reg:0 (Random.int 2)
         else set_cfg ~reg:1 (1 + Random.int 32)

let rand_program () =
  let prog = ref [] in
  let emit i = prog := i :: !prog in
  let n_blocks = 2 + Random.int 7 in
  for _ = 1 to n_blocks do
    if Random.int 3 = 0 then begin
      let counter = Random.int 2 in
      let n = 1 + Random.int 6 in
      let loop_start = List.length !prog in
      emit (setc ~counter n);
      let body = 1 + Random.int 2 in
      for _ = 1 to body do emit (rand_straight ()) done;
      emit (brnz ~counter ~target:(loop_start + 1))
    end else
      emit (rand_straight ())
  done;
  Array.of_list (List.rev !prog)

let seen = Hashtbl.create 8
let op_name = function
  | LOAD -> "LOAD" | SET -> "SET" | SHIFT -> "SHIFT" | SETC -> "SETC"
  | BRNZ -> "BRNZ" | BRPIN -> "BRPIN" | WAITPIN -> "WAITPIN" | SETM -> "SETM" | CRC -> "CRC"

let () =
  let seed = (try int_of_string Sys.argv.(1) with _ -> 20261101) in
  let n = (try int_of_string Sys.argv.(2) with _ -> 300) in
  let dir = (try Sys.argv.(3) with _ -> ".") in
  Random.init seed;
  let manifest = open_out (Filename.concat dir "manifest.txt") in
  for k = 0 to n - 1 do
    let prog = rand_program () in
    Array.iter (fun (i : Isa.t) -> Hashtbl.replace seen i.op ()) prog;
    (* ROM words *)
    let rom = open_out (Filename.concat dir (Printf.sprintf "rom_%d.hex" k)) in
    Array.iter (fun i -> Printf.fprintf rom "%08x\n" (Isa.encode i)) prog;
    close_out rom;
    (* emulator golden appts (with a step cap so we can mark non-terminating) *)
    let max_steps = 4000 in
    let r = Emu.run ~max_steps prog in
    let exp = open_out (Filename.concat dir (Printf.sprintf "exp_%d.txt" k)) in
    if r.Emu.steps >= max_steps then
      output_string exp "SKIP\n"
    else
      List.iter (fun (d, p, v) -> Printf.fprintf exp "%d %d %d\n" d p v) r.Emu.appts;
    close_out exp;
    Printf.fprintf manifest "%d %d\n" k (Array.length prog)
  done;
  close_out manifest;
  let cov =
    List.filter_map (fun op -> if Hashtbl.mem seen op then Some (op_name op) else None)
      [ LOAD; SET; SHIFT; SETC; BRNZ ] in
  Printf.printf "gen_vectors: wrote %d programs to %s (seed=%d)\n" n dir seed;
  Printf.printf "  straight-line verbs exercised: %s (%d/5)\n"
    (String.concat " " cov) (List.length cov)
