(* reactive_fuzz.ml -- E15 part (b): reactive-verb differential fuzzing + part
   (c): a coverage number.

   test/fuzz covers the DETERMINISTIC verbs (LOAD/SET/SHIFT/SETC/BRNZ) against a
   fixed idle input. This harness closes the reactive half: it generates random,
   terminating programs that CONTAIN BRPIN/WAITPIN and drives them with a random
   (but deterministic, per-program) oscillating input model, running the real
   Hardcaml sequencer (Cyclesim) and the OCaml golden emulator in lockstep and
   comparing ABSOLUTE fire-times (the `now` key). This is the property the
   reactive-rebase fix must hold on unpredictable programs, not just the one
   hand-written WAITPIN case in test/execsim.

   Coverage (part c): a control-flow-only shadow interpreter (self-contained
   here, NOT the correctness oracle -- the differential above is) counts which
   verbs and which branch OUTCOMES the generated corpus actually executed, and
   prints a coverage fraction over those buckets. *)

open Hardcaml
open Isa

(* ---------- RTL reactive harness (same wiring as test/execsim) ---------- *)
let sim = Cyclesim.create (Seq.create ())
let instr  = Cyclesim.in_port sim "instr"
let qready = Cyclesim.in_port sim "q_ready"
let qempty = Cyclesim.in_port sim "q_empty"
let pin_in = Cyclesim.in_port sim "pin_in"
let clear  = Cyclesim.in_port sim "clear"
let pc_o = Cyclesim.out_port sim "pc"
let qw   = Cyclesim.out_port ~clock_edge:Side.Before sim "q_write"
let qp   = Cyclesim.out_port ~clock_edge:Side.Before sim "q_pin"
let qv   = Cyclesim.out_port ~clock_edge:Side.Before sim "q_value"
let nw_b = Cyclesim.out_port ~clock_edge:Side.Before sim "now"
let nw_a = Cyclesim.out_port sim "now"

let run_rtl_react rom ~input =
  qready := Bits.vdd; qempty := Bits.vdd; pin_in := Bits.of_int ~width:16 0;
  instr := Bits.of_int ~width:32 0;
  clear := Bits.vdd; Cyclesim.cycle sim; clear := Bits.gnd;
  let appts = ref [] in
  let pc = ref 0 and now_mirror = ref 0 and overflow = ref false in
  (try
     for _ = 1 to 6000 do
       if !pc >= Array.length rom then raise Exit;
       let v = List.fold_left (fun a p -> if input p !now_mirror then a lor (1 lsl p) else a)
           0 (List.init 16 Fun.id) in
       pin_in := Bits.of_int ~width:16 v;
       instr := Bits.of_int ~width:32 rom.(!pc);
       Cyclesim.cycle sim;
       if Bits.to_int !qw = 1 then
         appts := (Bits.to_int !nw_b, Bits.to_int !qp, Bits.to_int !qv) :: !appts;
       pc := Bits.to_int !pc_o;
       now_mirror := Bits.to_int !nw_a
     done;
     overflow := true
   with Exit -> ());
  (List.rev !appts, !overflow)

let v_code = function Emu.L0 -> 0 | Emu.L1 -> 1 | Emu.Lz -> 2

(* ---------- random reactive-program generator ---------- *)
let rand_value () = match Random.int 3 with 0 -> Low | 1 -> High | _ -> HiZ
let rand_pin () = Random.int 8                 (* driven pins 0..7 *)
let rand_rpin () = 8 + Random.int 4            (* reactive/input pins 8..11 *)
let rand_delay () = 1 + Random.int 40

let rand_straight () =
  match Random.int 4 with
  | 0 -> load (Random.int 0x10000)
  | 1 -> set ~pin:(rand_pin ()) ~delay:(rand_delay ()) (rand_value ())
  | 2 -> shift ~pin:(rand_pin ()) ~delay:(rand_delay ()) ()
  | _ -> if Random.int 2 = 0 then set_cfg ~reg:0 (Random.int 2)
         else set_cfg ~reg:1 (1 + Random.int 16)

let rand_program () =
  let prog = ref [] in
  let emit i = prog := i :: !prog in
  let n_blocks = 3 + Random.int 8 in
  for _ = 1 to n_blocks do
    match Random.int 6 with
    | 0 | 1 -> emit (rand_straight ())
    | 2 ->                                       (* bounded BRNZ loop *)
      let counter = Random.int 2 in
      let n = 1 + Random.int 6 in
      let loop_start = List.length !prog in
      emit (setc ~counter n);
      for _ = 1 to 1 + Random.int 2 do emit (rand_straight ()) done;
      emit (brnz ~counter ~target:(loop_start + 1))
    | 3 -> emit (waitpin ~pin:(rand_rpin ()) ~level:(Random.int 2))
    | 4 ->                                       (* BRPIN forward (skip next) *)
      let cur = List.length !prog in
      emit (brpin ~pin:(rand_rpin ()) ~level:(Random.int 2) ~target:(cur + 2));
      emit (rand_straight ())                    (* the conditionally-skipped instr *)
    | _ -> emit (rand_straight ())
  done;
  Array.of_list (List.rev !prog)

(* deterministic oscillating input model, fixed per program *)
let make_input () =
  let period = Array.init 16 (fun _ -> 5 + Random.int 36) in
  let phase  = Array.init 16 (fun _ -> Random.int 2 = 0) in
  fun pin t ->
    let hi = ((t / period.(pin)) mod 2) = 0 in
    if phase.(pin) then hi else not hi

(* ---------- coverage: control-flow-only shadow (NOT the oracle) ---------- *)
type cov = (string, int) Hashtbl.t
let bump (c : cov) k = Hashtbl.replace c k (1 + (try Hashtbl.find c k with Not_found -> 0))

let trace (c : cov) (prog : Isa.t array) ~input =
  let pc = ref 0 and now = ref 0 and ca = ref 0 and cb = ref 0 and steps = ref 0 in
  (try
     while !pc >= 0 && !pc < Array.length prog && !steps < 6000 do
       incr steps;
       let i = prog.(!pc) in
       (match i.op with
        | LOAD -> bump c "LOAD"; incr pc
        | CRC -> bump c "CRC"; incr pc
        | SET when is_cfg i -> bump c "SET.cfg"; incr pc
        | SET -> bump c "SET"; now := !now + i.operand; incr pc
        | SHIFT -> bump c "SHIFT"; now := !now + i.operand; incr pc
        | SETC -> bump c "SETC"; (if ctr_sel i = 1 then cb := i.operand else ca := i.operand); incr pc
        | BRNZ ->
          bump c "BRNZ";
          let sel = ctr_sel i in
          let cur = if sel = 1 then !cb else !ca in
          if cur = 0 then (bump c "BRNZ.fallthrough"; incr pc)
          else (bump c "BRNZ.taken"; (if sel = 1 then decr cb else decr ca); pc := i.operand)
        | BRPIN ->
          bump c "BRPIN";
          let hi = input i.pin !now and want = (level i = 1) in
          if hi = want then (bump c "BRPIN.taken"; pc := i.operand)
          else (bump c "BRPIN.fallthrough"; incr pc)
        | WAITPIN ->
          bump c "WAITPIN";
          let want = (level i = 1) in
          if input i.pin !now = want then (bump c "WAITPIN.immediate"; incr pc)
          else begin
            bump c "WAITPIN.stalled";
            while input i.pin !now <> want && !steps < 6000 do incr now; incr steps done;
            incr pc
          end
        | SETM -> bump c "SETM"; incr pc)
     done
   with _ -> ())

let cov_buckets =
  [ "LOAD"; "SET"; "SET.cfg"; "SHIFT"; "SETC";
    "BRNZ"; "BRNZ.taken"; "BRNZ.fallthrough";
    "BRPIN"; "BRPIN.taken"; "BRPIN.fallthrough";
    "WAITPIN"; "WAITPIN.immediate"; "WAITPIN.stalled" ]

(* ---------- differential ---------- *)
let fails = ref 0
let examples = ref 0

let compare_one (c : cov) prog ~input =
  trace c prog ~input;
  let rom = Array.map Isa.encode prog in
  let rtl, rtl_over = run_rtl_react rom ~input in
  let r = Emu.run ~input ~max_steps:6000 prog in
  if rtl_over || r.Emu.steps >= 6000 then `Skipped
  else begin
    let gold = List.map (fun (e : Emu.event) -> (e.Emu.t, e.pin, v_code e.v)) r.Emu.events in
    if rtl = gold then `Ok
    else begin
      incr fails;
      if !examples < 5 then begin
        incr examples;
        let show l = String.concat " "
            (List.map (fun (t,p,v) -> Printf.sprintf "(t=%d,p=%d,v=%d)" t p v) l) in
        Printf.printf "  MISMATCH:\n";
        Array.iter (fun i -> Printf.printf "    %s\n" (Isa.to_string i)) prog;
        Printf.printf "    RTL:  %s\n    GOLD: %s\n" (show rtl) (show gold)
      end;
      `Bad
    end
  end

let () =
  Printf.printf "=== E15(b): reactive-verb differential fuzz (RTL sequencer == emulator, abs fire-times) ===\n";
  let seed = (try int_of_string Sys.argv.(1) with _ -> 20261101) in
  let n = (try int_of_string Sys.argv.(2) with _ -> 2000) in
  Random.init seed;
  let c : cov = Hashtbl.create 32 in
  let ok = ref 0 and skipped = ref 0 in
  for _ = 1 to n do
    let prog = rand_program () in
    let input = make_input () in
    match compare_one c prog ~input with
    | `Ok -> incr ok
    | `Skipped -> incr skipped
    | `Bad -> ()
  done;
  Printf.printf "  seed=%d  programs=%d  agreed=%d  skipped(non-terminating)=%d  mismatches=%d\n"
    seed n !ok !skipped !fails;
  (* coverage report *)
  let hit = List.filter (Hashtbl.mem c) cov_buckets in
  Printf.printf "=== E15(c): coverage over the reactive corpus ===\n";
  List.iter (fun b ->
      Printf.printf "  %-20s %s\n" b
        (if Hashtbl.mem c b then Printf.sprintf "x%d" (Hashtbl.find c b) else "MISSED"))
    cov_buckets;
  Printf.printf "  coverage: %d/%d buckets (%.0f%%)\n"
    (List.length hit) (List.length cov_buckets)
    (100.0 *. float (List.length hit) /. float (List.length cov_buckets));
  if !fails = 0 then
    Printf.printf "reactive-fuzz: RTL sequencer and emulator agree on all %d terminating reactive programs.\n" !ok
  else (Printf.eprintf "reactive-fuzz: %d MISMATCHES\n" !fails; exit 1)
