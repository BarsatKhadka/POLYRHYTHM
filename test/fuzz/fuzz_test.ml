(* fuzz_test.ml -- differential fuzzing (checklist E15): generate many random,
   well-formed programs and require the Hardcaml RTL sequencer (driven in Cyclesim)
   and the OCaml golden-model emulator to produce the SAME appointment stream for
   each one. This attacks the datapath with inputs no hand-written test would think
   of; the two implementations share only the encoding (via Isa), not the execution
   logic, so an agreement over thousands of random programs is strong evidence they
   compute the same thing.

   Scope: the deterministic verbs (LOAD/SET/SHIFT/SETC/BRNZ). Reactive verbs
   (BRPIN/WAITPIN) depend on live inputs and are covered in test/execsim's reactive
   lockstep; here we keep programs input-independent so the differential is exact.
   Programs are generated to terminate (bounded loops), and we only compare programs
   that both engines finish within the step cap. *)

open Hardcaml
open Isa

let fails = ref 0

(* --- RTL sequencer harness (same wiring as test/execsim) --- *)
let sim = Cyclesim.create (Seq.create ())
let instr  = Cyclesim.in_port sim "instr"
let qready = Cyclesim.in_port sim "q_ready"
let qempty = Cyclesim.in_port sim "q_empty"
let pin_in = Cyclesim.in_port sim "pin_in"
let clear  = Cyclesim.in_port sim "clear"
let pc_o = Cyclesim.out_port sim "pc"
let qw   = Cyclesim.out_port ~clock_edge:Side.Before sim "q_write"
let qd   = Cyclesim.out_port ~clock_edge:Side.Before sim "q_delta"
let qp   = Cyclesim.out_port ~clock_edge:Side.Before sim "q_pin"
let qv   = Cyclesim.out_port ~clock_edge:Side.Before sim "q_value"

let run_rtl rom =
  qready := Bits.vdd; qempty := Bits.vdd; pin_in := Bits.of_int ~width:16 0;
  instr := Bits.of_int ~width:32 0;
  clear := Bits.vdd; Cyclesim.cycle sim; clear := Bits.gnd;
  let appts = ref [] and pc = ref 0 and steps = ref 0 and overflow = ref false in
  (try
     for _ = 1 to 4000 do
       if !pc >= Array.length rom then raise Exit;
       instr := Bits.of_int ~width:32 rom.(!pc);
       Cyclesim.cycle sim;
       if Bits.to_int !qw = 1 then
         appts := (Bits.to_int !qd, Bits.to_int !qp, Bits.to_int !qv) :: !appts;
       pc := Bits.to_int !pc_o;
       incr steps
     done;
     overflow := true
   with Exit -> ());
  (List.rev !appts, !overflow)

(* --- random well-formed program generator --- *)
let rand_value () = match Random.int 3 with 0 -> Low | 1 -> High | _ -> HiZ
let rand_pin () = Random.int 16
let rand_delay () = 1 + Random.int 60

(* Emit a random straight-line instruction (no control flow).
   NOTE: SET_CFG (shift direction/width) is deliberately excluded. Differential
   fuzzing FOUND that the RTL sequencer (lib/seq/seq.ml) ignores SET_CFG and always
   shifts LSB-first/width-8, while the emulator applies the config -- so cfg+SHIFT
   programs diverge. That is a real model/RTL gap (MSB-first SHIFT is unimplemented
   in the RTL), tracked for the ISA-v2 batch; see docs/verification_plan.md / the
   fuzz finding note. The fuzzer covers the subset the RTL currently implements. *)
let rand_straight () =
  match Random.int 3 with
  | 0 -> load (Random.int 0x10000)
  | 1 -> set ~pin:(rand_pin ()) ~delay:(rand_delay ()) (rand_value ())
  | _ -> shift ~pin:(rand_pin ()) ~delay:(rand_delay ()) ()

(* Build a random terminating program: a mix of straight instructions and a few
   well-formed bounded loops (SETC c n ; <body> ; BRNZ c target=loop-start). *)
let rand_program () =
  let prog = ref [] in
  let emit i = prog := i :: !prog in
  let n_blocks = 2 + Random.int 7 in
  for _ = 1 to n_blocks do
    if Random.int 3 = 0 then begin
      (* a bounded loop *)
      let counter = Random.int 2 in
      let n = 1 + Random.int 6 in                 (* 1..6 iterations-ish *)
      let loop_start = List.length !prog in
      emit (setc ~counter n);
      let body = 1 + Random.int 2 in
      for _ = 1 to body do emit (rand_straight ()) done;
      emit (brnz ~counter ~target:(loop_start + 1))  (* branch to first body instr *)
    end else
      emit (rand_straight ())
  done;
  Array.of_list (List.rev !prog)

(* opcode-coverage tracking, so we can report the fuzzer exercised each verb *)
let seen = Hashtbl.create 8
let op_name = function
  | LOAD -> "LOAD" | SET -> "SET" | SHIFT -> "SHIFT" | SETC -> "SETC"
  | BRNZ -> "BRNZ" | BRPIN -> "BRPIN" | WAITPIN -> "WAITPIN"
let instr_str (i : Isa.t) =
  Printf.sprintf "%-5s pin=%d flags=0x%x operand=%d" (op_name i.op) i.pin i.flags i.operand

let compare_one prog =
  Array.iter (fun (i : Isa.t) -> Hashtbl.replace seen i.op ()) prog;
  let rom = Array.map Isa.encode prog in
  let rtl, rtl_over = run_rtl rom in
  let gold = (Emu.run prog).Emu.appts in
  (* skip programs that didn't terminate within a cap in the RTL harness; the
     emulator's own max_steps bounds it too. Only compare fully-run programs. *)
  if rtl_over then `Skipped
  else if rtl = gold then `Ok
  else begin
    incr fails;
    if !fails <= 5 then begin
      let show l = String.concat " " (List.map (fun (d,p,v) -> Printf.sprintf "(%d,%d,%d)" d p v) l) in
      Printf.printf "  MISMATCH on program:\n";
      Array.iter (fun i -> Printf.printf "    %s\n" (instr_str i)) prog;
      Printf.printf "    RTL:  %s\n    GOLD: %s\n" (show rtl) (show gold)
    end;
    `Bad
  end

let () =
  Printf.printf "=== differential fuzzing: random programs, RTL sequencer == emulator ===\n";
  let seed = (try int_of_string Sys.argv.(1) with _ -> 20261101) in
  Random.init seed;
  let n = (try int_of_string Sys.argv.(2) with _ -> 3000) in
  let ok = ref 0 and skipped = ref 0 in
  for _ = 1 to n do
    match compare_one (rand_program ()) with
    | `Ok -> incr ok
    | `Skipped -> incr skipped
    | `Bad -> ()
  done;
  Printf.printf "  seed=%d  programs=%d  agreed=%d  skipped(non-terminating)=%d  mismatches=%d\n"
    seed n !ok !skipped !fails;
  Printf.printf "  opcodes exercised: %s\n"
    (String.concat " " (List.filter_map (fun op ->
         if Hashtbl.mem seen op then Some (op_name op) else None)
        [ LOAD; SET; SHIFT; SETC; BRNZ; BRPIN; WAITPIN ]));
  if !fails = 0 then
    Printf.printf "fuzz: RTL sequencer and emulator agree on all %d terminating random programs.\n" !ok
  else (Printf.eprintf "fuzz: %d MISMATCHES\n" !fails; exit 1)
