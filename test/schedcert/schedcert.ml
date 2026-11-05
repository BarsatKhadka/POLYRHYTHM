(* schedcert.ml -- a static FIRMWARE SCHEDULABILITY CERTIFICATE.

   The model-level timely-delivery theorem (formal/timely_z3.py) proves: under A1
   (fire-times strictly increasing) and A2 (e[k] <= f[k] -- each appointment is
   enqueued by its deadline), the time base fires every appointment at exactly its
   deadline. A2 was the open assumption: "does the sequencer actually keep up?"

   This tool DISCHARGES A2 per-firmware, statically, using the sequencer's real
   timing model (two-phase fetch = 2 clocks / instruction; the time base advances
   1 tick / clock). For a program it computes, for every emitted appointment k:
     e[k] = clocks from the first appointment's enqueue to appointment k's enqueue
          = 2 * (instructions executed between them)      [when it is PRODUCED]
     f[k] = the appointment's fire-time (cumulative SET/SHIFT delays)  [its DEADLINE]
   and certifies  e[k] <= f[k]  for all k (A2 holds), reporting the worst-case
   slack. A program that passes is guaranteed timely by the theorem; one that fails
   is flagged with the offending appointment (the STANDARD.md static-timing / §9
   feature, and a static pre-run guarantee where ARTIQ only traps underflow at
   runtime). Reactive waits (WAITPIN) make timing input-dependent, so a program
   containing one is reported as "reactive -- runway holds up to the wait" rather
   than certified end-to-end. *)

open Isa

let fails = ref 0
let check name c = Printf.printf "  [%s] %s\n" (if c then "PASS" else "FAIL") name; if not c then incr fails

let cpi = 2   (* clocks per instruction: two-phase fetch *)

(* walk the program following real control flow; return (e,f) per appointment and
   whether a WAITPIN was hit (timing becomes input-dependent past that point). *)
let trace prog =
  let pc = ref 0 and now = ref 0 and steps = ref 0 and ca = ref 0 and cb = ref 0 in
  let emits = ref [] and reactive = ref false and guard = ref 0 in
  (try
     while !guard < 1_000_000 do
       incr guard;
       if !pc < 0 || !pc >= Array.length prog then raise Exit;
       let i = prog.(!pc) in
       incr steps;                               (* one instruction executed *)
       (match i.op with
        | LOAD -> incr pc
        | CRC -> incr pc
        | SET when is_cfg i -> incr pc
        | SET | SHIFT ->
          emits := (!steps, !now) :: !emits;      (* (exec-step, fire-time) *)
          now := !now + i.operand; incr pc
        | SETC -> (if ctr_sel i = 1 then cb else ca) := i.operand; incr pc
        | BRNZ ->
          let sel = ctr_sel i in
          let c = if sel = 1 then !cb else !ca in
          if c = 0 then incr pc
          else ((if sel = 1 then cb := c - 1 else ca := c - 1); pc := i.operand)
        | BRPIN -> incr pc                        (* static: fall through *)
        | SETM ->
          (* A2 atomic multi-pin write: a zero-delay appointment at the current
             fire-time cursor (operand is the mask, not a delay), so [now] is
             unchanged -- exactly a chained SET at the present time. *)
          emits := (!steps, !now) :: !emits; incr pc
        | WAITPIN -> reactive := true; raise Exit)
     done
   with Exit -> ());
  (List.rev !emits, !reactive)

(* certify A2 for a program; returns (ok, min_slack, offending) *)
let certify prog =
  let emits, reactive = trace prog in
  match emits with
  | [] -> (true, max_int, reactive, None)
  | (s0, f0) :: rest ->
    (* k=0 is the anchor (e=f=0 by construction); the real constraints are k>=1 *)
    let worst = ref max_int and bad = ref None in
    List.iter (fun (s, f) ->
        let e = cpi * (s - s0) in       (* clocks since first enqueue *)
        let deadline = f - f0 in        (* ticks since first enqueue (tb starts 0) *)
        let slack = deadline - e in
        if slack < !worst then worst := slack;
        if slack < 0 && !bad = None then bad := Some (e, deadline)) rest;
    let worst = if rest = [] then max_int else !worst in
    (worst >= 0, worst, reactive, !bad)

let report name prog =
  let ok, slack, reactive, bad = certify prog in
  let tag = if reactive then " (reactive: certified up to the WAITPIN)" else "" in
  (match bad with
   | Some (e, d) -> Printf.printf "    A2 VIOLATED: an appointment is produced at clock %d but its deadline is tick %d\n" e d
   | None -> ());
  let slack_s = if slack = max_int then "n/a (single appointment before any wait)"
                else Printf.sprintf "%d clocks" slack in
  check (Printf.sprintf "%-8s A2 holds (worst-case runway slack = %s)%s" name slack_s tag) ok

let () =
  Printf.printf "=== firmware schedulability certificate: discharging A2 (e[k] <= f[k]) per program ===\n";
  (* UART TX 0x55: the real appointment program *)
  report "UART"
    Isa.[| load 0x55; setc ~counter:0 7;
           set ~pin:0 ~delay:434 Low;
           shift ~pin:0 ~delay:434 ();
           brnz ~counter:0 ~target:3;
           set ~pin:0 ~delay:434 High |];
  (* SPI-ish: data + clock pulses in a loop, short delays -- still schedulable *)
  report "SPI"
    Isa.[| load 0xB4; setc ~counter:0 7;
           shift ~pin:1 ~delay:10 ();
           set ~pin:0 ~delay:10 High;
           set ~pin:0 ~delay:10 Low;
           brnz ~counter:0 ~target:2 |];
  (* a deliberately UNschedulable program: emit every instruction with delay 1,
     but the loop body costs 2 instrs (4 clocks) per 1-tick gap -> A2 must FAIL.
     This proves the certificate is discriminating, not vacuous. *)
  let unsched =
    Isa.[| load 0x0; setc ~counter:0 20;
           set ~pin:0 ~delay:1 High;
           brnz ~counter:0 ~target:2 |] in
  let ok, slack, _, _ = certify unsched in
  check (Printf.sprintf "UNSCHED correctly flagged as NOT timely (worst slack = %d < 0)" slack) (not ok);
  (* a reactive program: certified up to the wait *)
  report "reactive"
    Isa.[| set ~pin:0 ~delay:10 High; waitpin ~pin:8 ~level:1; set ~pin:0 ~delay:10 Low |];
  if !fails = 0 then
    Printf.printf "schedcert: A2 discharged for the certified programs; the timely-delivery theorem's runway assumption is met (and the checker catches a non-schedulable program).\n"
  else (Printf.eprintf "schedcert: %d FAILED\n" !fails; exit 1)
