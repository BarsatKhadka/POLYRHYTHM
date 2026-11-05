(* debugger.ml -- D6: the single-step debugger / trace views (docs/debugger.md).

   A command-line debugger over the PE-Chip appointment model. It steps a program
   one instruction at a time and renders:
     View 1  single-step   : PC + disassembly + shifter + counters + cfg + now,
                             one row per retired instruction;
     View 2  appt-queue    : the appointment stream as issued (program order)
                             vs when it fires (time order) + an ASCII timeline.

   docs/debugger.md specifies these as thin readers over an `on_step` hook added
   to Emu.run. That hook cannot be added here without modifying lib/emu, so this
   tool carries a self-contained stepper that mirrors emu.ml's verb semantics
   exactly and then CROSS-CHECKS its own appointment/event stream against the
   golden Emu.run for the same program -- so the debugger provably cannot drift
   from the emulator (the discipline docs/debugger.md asks for).

   Usage:
     debugger            -- demo: single-step + appt-queue of a good UART frame
     debugger --bug      -- the seeded off-by-one walk-through (bug surfaced)
     debugger --both     -- both, side by side
*)

open Isa

(* ---------------------------------------------------------------------- *)
(* self-contained stepper -- mirrors lib/emu/emu.ml, exposing per-step state *)
(* ---------------------------------------------------------------------- *)
let cfg_shiftdir = 0 and cfg_shiftwidth = 1

type edge = { e_pin : int; e_v : int }      (* value 0/1/2 *)
type srow = {
  n : int;                 (* step counter *)
  pc : int;
  instr : Isa.t;
  now_before : int;
  now_after : int;
  shifter : int;
  ca : int; cb : int;
  msb : bool; width : int;
  edge : edge option;                 (* edge emitted this step, if any *)
  appt : (int * int * int) option;    (* (delta,pin,value) pushed this step *)
}

let default_input (_ : int) (_ : int) = true

(* returns (rows, events, appts) where events/appts are in execution order *)
let step_trace ?(input = default_input) ?(max_steps = 100_000) (prog : Isa.t array) =
  let pc = ref 0 and now = ref 0 and shifter = ref 0 and ca = ref 0 and cb = ref 0 in
  let crc = ref 0xFFFF in
  let msb = ref false and width = ref 8 in
  let rx_fifo = ref [] in
  let rows = ref [] and events = ref [] and appts = ref [] in
  let steps = ref 0 and running = ref true in
  while !running && !steps < max_steps do
    incr steps;
    if !pc < 0 || !pc >= Array.length prog then running := false
    else begin
      let i = prog.(!pc) in
      let pc0 = !pc and now0 = !now and sh0 = !shifter in
      let ca0 = !ca and cb0 = !cb and msb0 = !msb and w0 = !width in
      let edge = ref None and appt = ref None in
      (match i.op with
       | LOAD -> shifter := i.operand; incr pc
       | SET when is_cfg i ->
         if i.pin = cfg_shiftdir then msb := (i.operand <> 0)
         else if i.pin = cfg_shiftwidth then width := (if i.operand = 0 then 8 else i.operand);
         incr pc
       | SET ->
         let v = i.flags land 0b11 in
         edge := Some { e_pin = i.pin; e_v = v };
         appt := Some (i.operand, i.pin, v);
         events := { Emu.t = !now; pin = i.pin; v = Emu.lvl_of_value v } :: !events;
         appts := (i.operand, i.pin, v) :: !appts;
         now := !now + i.operand; incr pc
       | SHIFT ->
         let bit = if !msb then (!shifter lsr (!width - 1)) land 1 else !shifter land 1 in
         edge := Some { e_pin = i.pin; e_v = bit };
         appt := Some (i.operand, i.pin, bit);
         events := { Emu.t = !now; pin = i.pin; v = Emu.lvl_of_bit bit } :: !events;
         appts := (i.operand, i.pin, bit) :: !appts;
         shifter := (if !msb then (!shifter lsl 1) land ((1 lsl !width) - 1) else !shifter lsr 1);
         now := !now + i.operand; incr pc
       | SETC -> (if ctr_sel i = 1 then cb := i.operand else ca := i.operand); incr pc
       | BRNZ ->
         let sel = ctr_sel i in
         let c = if sel = 1 then !cb else !ca in
         if c = 0 then incr pc
         else ((if sel = 1 then cb := c - 1 else ca := c - 1); pc := i.operand)
       | BRPIN ->
         let hi = input i.pin !now and want = (level i = 1) in
         if hi = want then pc := i.operand else incr pc
       | WAITPIN ->
         let want = (level i = 1) in
         if input i.pin !now = want then incr pc else now := !now + 1
       | SETM ->
         (* RXLD is the one SETM-family verb the demo may use; the others are
            modeled minimally (no edge) for completeness. *)
         (match setm_kind i with
          | RxLoad -> (match !rx_fifo with x :: r -> shifter := x; rx_fifo := r | [] -> shifter := 0)
          | _ -> ());
         incr pc
       | CRC ->
         (match crc_mode i with
          | m when m = crc_init -> crc := 0xFFFF
          | m when m = crc_feed ->
            crc := !crc lxor (!shifter land 0xFF);
            for _ = 0 to 7 do
              crc := if !crc land 1 = 1 then (!crc lsr 1) lxor 0xA001 else !crc lsr 1
            done
          | _ -> shifter := (!crc lxor 0xFFFF) land 0xFFFF);
         incr pc);
      rows := { n = !steps; pc = pc0; instr = i; now_before = now0; now_after = !now;
                shifter = sh0; ca = ca0; cb = cb0; msb = msb0; width = w0;
                edge = !edge; appt = !appt } :: !rows
    end
  done;
  (List.rev !rows, List.rev !events, List.rev !appts)

(* ---------------------------------------------------------------------- *)
(* View 1 -- single-step                                                   *)
(* ---------------------------------------------------------------------- *)
let view1 rows =
  Printf.printf "VIEW 1 -- single-step (one row per retired instruction)\n\n";
  Printf.printf "step  pc  %-18s now   ->now'  sh     c0 c1  cfg       edge\n" "instruction";
  Printf.printf "----  --  %-18s ----  -----  -----  -- --  --------  ------------\n" (String.make 18 '-');
  List.iter (fun r ->
      let nowp = match r.edge with Some _ -> Printf.sprintf "%d" r.now_after | None -> "." in
      let edge = match r.edge with
        | Some e ->
          let vs = match e.e_v with 0 -> "0" | 1 -> "1" | 2 -> "Z" | _ -> "?" in
          Printf.sprintf "p%d=%s @%d" e.e_pin vs r.now_before
        | None -> "-" in
      let cfg = Printf.sprintf "%s w%d" (if r.msb then "msb" else "lsb") r.width in
      Printf.printf "%4d  %2d  %-18s %4d  %5s  %04X   %2d %2d  %-8s  %s\n"
        r.n r.pc (Isa.to_string r.instr) r.now_before nowp
        (r.shifter land 0xFFFF) r.ca r.cb cfg edge)
    rows;
  Printf.printf "\n"

(* ---------------------------------------------------------------------- *)
(* View 2 -- appointment-queue + ASCII timeline                            *)
(* ---------------------------------------------------------------------- *)
let view2 rows events =
  Printf.printf "VIEW 2 -- appointment queue (issued order vs fire-time order) + timeline\n\n";
  (* collect (issued@step, fire_time, pin, value, hold) in issue order *)
  let appts =
    List.filter_map (fun r -> match r.appt with
        | Some (delta, pin, v) -> Some (r.n, r.now_before, pin, v, delta)
        | None -> None) rows in
  Printf.printf "  #  issued@step  fire_time  pin  value  hold(delta)\n";
  Printf.printf " --- -----------  ---------  ---  -----  -----------\n";
  List.iteri (fun k (st, ft, pin, v, hold) ->
      let vs = match v with 0 -> "0" | 1 -> "1" | 2 -> "Z" | _ -> "?" in
      Printf.printf " %3d %11d  %9d  p%-2d   %-5s  %d\n" k st ft pin vs hold)
    appts;
  (* ASCII timeline: one lane per pin, columns at each distinct fire_time *)
  let cols = List.sort_uniq compare (List.map (fun (_, ft, _, _, _) -> ft) appts) in
  let pins = List.sort_uniq compare (List.map (fun (_, _, p, _, _) -> p) appts) in
  if cols <> [] && pins <> [] then begin
    Printf.printf "\n  timeline (columns = fire times; high=~ low=_ hiZ=z):\n\n";
    (* header of times *)
    Printf.printf "            ";
    List.iter (fun t -> Printf.printf "%-6d" t) cols;
    Printf.printf "\n";
    List.iter (fun p ->
        Printf.printf "    p%-2d  " p;
        List.iter (fun t ->
            let v = Emu.level_at events ~idle:Emu.L1 ~pin:p ~t in
            let g = match v with Emu.L0 -> '_' | Emu.L1 -> '~' | Emu.Lz -> 'z' in
            Printf.printf "%c     " g) cols;
        Printf.printf "\n") pins;
    (* caret row: appointment index under its fire time (first pin's lane width) *)
    Printf.printf "          ";
    List.iteri (fun k (_, ft, _, _, _) ->
        ignore k; ignore ft) appts;
    (* carets aligned to columns, labeling each column with the appt indices firing there *)
    Printf.printf "  ";
    List.iter (fun t ->
        let idxs = List.filteri (fun _ _ -> true) appts
                   |> List.mapi (fun k (_, ft, _, _, _) -> (k, ft))
                   |> List.filter (fun (_, ft) -> ft = t)
                   |> List.map (fun (k, _) -> string_of_int k) in
        Printf.printf "^%-5s" (String.concat "," idxs)) cols;
    Printf.printf "\n"
  end;
  Printf.printf "\n";
  List.length appts

(* ---------------------------------------------------------------------- *)
(* cross-check vs the golden Emu.run                                       *)
(* ---------------------------------------------------------------------- *)
let crosscheck prog events appts =
  let g = Emu.run prog in
  let g_ev = List.map (fun (e : Emu.event) -> (e.Emu.t, e.pin, e.v)) g.Emu.events in
  let d_ev = List.map (fun (e : Emu.event) -> (e.Emu.t, e.pin, e.v)) events in
  let ev_ok = g_ev = d_ev and appt_ok = g.Emu.appts = appts in
  Printf.printf "  cross-check vs golden Emu.run:  events %s  appts %s  (final_pc=%d steps=%d)\n"
    (if ev_ok then "MATCH" else "DIFFER") (if appt_ok then "MATCH" else "DIFFER")
    g.Emu.final_pc g.Emu.steps;
  ev_ok && appt_ok

(* ---------------------------------------------------------------------- *)
(* sample programs                                                         *)
(* ---------------------------------------------------------------------- *)
let uart_period = 434
let tx = 0

let uart_tx ?(count = 7) byte =
  [| load byte;
     setc ~counter:0 count;
     set ~pin:tx ~delay:uart_period Low;
     shift ~pin:tx ~delay:uart_period ();
     brnz ~counter:0 ~target:3;
     set ~pin:tx ~delay:uart_period High |]

let count_shifts rows =
  List.fold_left (fun a r -> if r.instr.op = SHIFT then a + 1 else a) 0 rows

let run_demo () =
  Printf.printf "============================================================\n";
  Printf.printf " D6 DEBUGGER DEMO -- good UART frame, byte=0x55, period=%d\n" uart_period;
  Printf.printf "============================================================\n\n";
  let prog = uart_tx 0x55 in
  let rows, events, appts = step_trace prog in
  view1 rows;
  let napp = view2 rows events in
  let ok = crosscheck prog events appts in
  let final_now = match List.rev rows with r :: _ -> r.now_after | [] -> 0 in
  Printf.printf "  summary: %d SHIFT rows (8 data bits), %d appointments, final now=%d\n"
    (count_shifts rows) napp final_now;
  ok

let run_bug () =
  Printf.printf "============================================================\n";
  Printf.printf " D6 SEEDED-BUG WALK-THROUGH -- off-by-one: SETC c0,6 (was 7)\n";
  Printf.printf "============================================================\n\n";
  Printf.printf "The firmware author wrote `setc c0, 6` instead of `setc c0, 7`.\n";
  Printf.printf "Nothing is syntactically wrong; the frame is simply one bit short.\n\n";
  let good = uart_tx 0x55 and bug = uart_tx ~count:6 0x55 in
  let grows, _, _ = step_trace good in
  let brows, bevents, bappts = step_trace bug in
  view1 brows;
  let bnapp = view2 brows bevents in
  let ok = crosscheck bug bevents bappts in
  let gshift = count_shifts grows and bshift = count_shifts brows in
  let gnow = (match List.rev grows with r :: _ -> r.now_after | [] -> 0) in
  let bnow = (match List.rev brows with r :: _ -> r.now_after | [] -> 0) in
  Printf.printf "  >> BUG SURFACED:\n";
  Printf.printf "     View 1: count the SHIFT rows -- %d data bits, not %d.\n" bshift gshift;
  Printf.printf "             the c0 column starts at 6 (reads `SETC c0, 6`), the off-by-one at source.\n";
  Printf.printf "     View 2: %d appointments, not %d; the stop edge fires at now=%d (good=%d),\n"
    bnapp (bnapp + 1) bnow gnow;
  Printf.printf "             the tx lane is one bit-cell short of a known-good frame.\n";
  Printf.printf "     The program ran to completion (final_pc reached the end) yet the waveform\n";
  Printf.printf "     is short -- the bug is in what was ISSUED, not in control flow. That is the\n";
  Printf.printf "     decoupling the appointment-queue view makes visible.\n\n";
  ok && bshift = gshift - 1

let () =
  let arg = if Array.length Sys.argv > 1 then Sys.argv.(1) else "" in
  let ok =
    match arg with
    | "--bug" -> run_bug ()
    | "--both" -> let a = run_demo () in Printf.printf "\n"; let b = run_bug () in a && b
    | _ -> run_demo ()
  in
  if ok then Printf.printf "debugger: views rendered; stepper matches the golden Emu.run.\n"
  else (Printf.eprintf "debugger: cross-check FAILED (stepper drifted from Emu.run)\n"; exit 1)
