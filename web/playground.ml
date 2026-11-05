(* playground.ml -- D7 browser playground entry point.

   Compiled to JavaScript with js_of_ocaml, this module exposes one function on
   the global object, [peChipRun], callable from the browser (index.html) or from
   Node (the smoke test). It:
     1. parses a small textual assembly into an [Isa.t array] (the same ISA the
        hardware and the emulator share -- lib/isa/isa.ml),
     2. runs the cycle-honest emulator [Emu.run] (lib/emu/emu.ml) to get the pin
        waveform (events), appointments and captures, and
     3. discharges the firmware schedulability certificate A2 (e[k] <= f[k]) -- the
        logic is copied in from test/schedcert/schedcert.ml, as other tests do, so
        the playground stays self-contained with no network and no server.

   The result is a plain JS object the page renders as a timing diagram + a
   certificate verdict. Nothing here touches the filesystem or the network. *)

open Js_of_ocaml

(* ---------------------------------------------------------------------- *)
(* Textual assembly parser.                                               *)
(*                                                                         *)
(* One instruction per line; '#' or ';' starts a comment; blank lines are  *)
(* ignored. Tokens are whitespace-separated. Grammar (case-insensitive):   *)
(*                                                                         *)
(*   load   <imm>                 ; stage the shift/accumulator            *)
(*   set    p<pin> <0|1|Z> [<delay>]                                       *)
(*   shift  p<pin> [<delay>]                                               *)
(*   setc   c<0|1> <n>                                                     *)
(*   brnz   c<0|1> <target>                                                *)
(*   brpin  p<pin> <level> <target>                                        *)
(*   waitpin p<pin> <level>                                                *)
(*   setm   <mask> <drive|hiz>       ; mask is hex (0x..) or decimal       *)
(*   sample <mask>                                                         *)
(*   tstamp p<pin> <rising|falling>                                        *)
(*   cfg    <reg> <imm>              ; set_cfg: reg 0=shiftdir 1=width      *)
(*                                                                         *)
(* <imm>/<delay>/<n>/<mask> accept 0x-hex or decimal. Arrows like "->3"    *)
(* on branch targets are tolerated.                                        *)
(* ---------------------------------------------------------------------- *)

exception Parse_error of string

let strip_comment line =
  let cut c s =
    match String.index_opt s c with Some i -> String.sub s 0 i | None -> s
  in
  cut ';' (cut '#' line)

let split_ws s =
  String.split_on_char ' ' s
  |> List.concat_map (String.split_on_char '\t')
  |> List.filter (fun t -> t <> "")

(* integer literal: decimal, 0x-hex, optional leading "->" or "p"/"c" prefix
   stripped by callers. *)
let parse_int ctx tok =
  let tok =
    if String.length tok >= 2 && String.sub tok 0 2 = "->"
    then String.sub tok 2 (String.length tok - 2)
    else tok
  in
  try
    if String.length tok >= 2 && (String.sub tok 0 2 = "0x" || String.sub tok 0 2 = "0X")
    then int_of_string tok
    else int_of_string tok
  with _ -> raise (Parse_error (Printf.sprintf "%s: expected a number, got %S" ctx tok))

(* strip a one-char prefix like 'p' or 'c' then parse the index *)
let parse_indexed ctx prefix tok =
  let t =
    if String.length tok >= 1 && Char.lowercase_ascii tok.[0] = prefix
    then String.sub tok 1 (String.length tok - 1)
    else tok
  in
  parse_int ctx t

let parse_value ctx tok =
  match String.lowercase_ascii tok with
  | "0" | "low" -> Isa.Low
  | "1" | "high" -> Isa.High
  | "z" | "hiz" -> Isa.HiZ
  | _ -> raise (Parse_error (Printf.sprintf "%s: expected 0|1|Z, got %S" ctx tok))

let nth_opt l n = List.nth_opt l n

let parse_line lineno raw : Isa.t option =
  let toks = split_ws (strip_comment raw) in
  match toks with
  | [] -> None
  | mnem :: args ->
    let err msg = raise (Parse_error (Printf.sprintf "line %d: %s" lineno msg)) in
    let arg i name =
      match nth_opt args i with
      | Some a -> a
      | None -> err (Printf.sprintf "%s expects a %s argument" mnem name)
    in
    let m = String.lowercase_ascii mnem in
    let instr =
      match m with
      | "load" -> Isa.load (parse_int "load imm" (arg 0 "immediate"))
      | "set" ->
        let pin = parse_indexed "set pin" 'p' (arg 0 "pin") in
        let v = parse_value "set value" (arg 1 "value") in
        let delay = match nth_opt args 2 with
          | Some d -> parse_indexed "set delay" 'd' d | None -> 0 in
        Isa.set ~pin ~delay v
      | "shift" ->
        let pin = parse_indexed "shift pin" 'p' (arg 0 "pin") in
        let delay = match nth_opt args 1 with
          | Some d -> parse_indexed "shift delay" 'd' d | None -> 0 in
        Isa.shift ~pin ~delay ()
      | "setc" ->
        let counter = parse_indexed "setc counter" 'c' (arg 0 "counter") in
        Isa.setc ~counter (parse_int "setc n" (arg 1 "count"))
      | "brnz" ->
        let counter = parse_indexed "brnz counter" 'c' (arg 0 "counter") in
        Isa.brnz ~counter ~target:(parse_int "brnz target" (arg 1 "target"))
      | "brpin" ->
        let pin = parse_indexed "brpin pin" 'p' (arg 0 "pin") in
        Isa.brpin ~pin ~level:(parse_int "brpin level" (arg 1 "level"))
          ~target:(parse_int "brpin target" (arg 2 "target"))
      | "waitpin" ->
        let pin = parse_indexed "waitpin pin" 'p' (arg 0 "pin") in
        Isa.waitpin ~pin ~level:(parse_int "waitpin level" (arg 1 "level"))
      | "setm" ->
        let mask = parse_int "setm mask" (arg 0 "mask") in
        let mode = match String.lowercase_ascii (arg 1 "mode") with
          | "hiz" | "release" -> Isa.Release
          | "drive" | _ -> Isa.Drive in
        Isa.setm ~mask ~mode ()
      | "sample" -> Isa.sample ~mask:(parse_int "sample mask" (arg 0 "mask")) ()
      | "tstamp" ->
        let pin = parse_indexed "tstamp pin" 'p' (arg 0 "pin") in
        let edge = match String.lowercase_ascii (arg 1 "edge") with
          | "falling" | "fall" | "0" -> Isa.Falling | _ -> Isa.Rising in
        Isa.tstamp ~pin ~edge ()
      | "cfg" ->
        Isa.set_cfg ~reg:(parse_int "cfg reg" (arg 0 "reg"))
          (parse_int "cfg imm" (arg 1 "imm"))
      | _ -> err (Printf.sprintf "unknown mnemonic %S" mnem)
    in
    Some instr

let parse_program (src : string) : Isa.t array =
  String.split_on_char '\n' src
  |> List.mapi (fun i line -> (i + 1, line))
  |> List.filter_map (fun (n, line) -> parse_line n line)
  |> Array.of_list

(* ---------------------------------------------------------------------- *)
(* Schedulability certificate -- copied from test/schedcert/schedcert.ml.  *)
(* Discharges A2 (e[k] <= f[k]) statically for the given program.          *)
(* ---------------------------------------------------------------------- *)

let cpi = 2 (* clocks per instruction: two-phase fetch *)

let trace (prog : Isa.t array) =
  let open Isa in
  let pc = ref 0 and now = ref 0 and steps = ref 0 and ca = ref 0 and cb = ref 0 in
  let emits = ref [] and reactive = ref false and guard = ref 0 in
  (try
     while !guard < 1_000_000 do
       incr guard;
       if !pc < 0 || !pc >= Array.length prog then raise Exit;
       let i = prog.(!pc) in
       incr steps;
       (match i.op with
        | LOAD -> incr pc
        | SET when is_cfg i -> incr pc
        | SET | SHIFT ->
          emits := (!steps, !now) :: !emits;
          now := !now + i.operand; incr pc
        | SETC -> (if ctr_sel i = 1 then cb else ca) := i.operand; incr pc
        | BRNZ ->
          let sel = ctr_sel i in
          let c = if sel = 1 then !cb else !ca in
          if c = 0 then incr pc
          else ((if sel = 1 then cb := c - 1 else ca := c - 1); pc := i.operand)
        | BRPIN -> incr pc
        | SETM -> emits := (!steps, !now) :: !emits; incr pc
        | CRC -> incr pc
        | WAITPIN -> reactive := true; raise Exit)
     done
   with Exit -> ());
  (List.rev !emits, !reactive)

(* returns (ok, min_slack, reactive, bad) where bad = Some (e, deadline) *)
let certify prog =
  let emits, reactive = trace prog in
  match emits with
  | [] -> (true, max_int, reactive, None)
  | (s0, f0) :: rest ->
    let worst = ref max_int and bad = ref None in
    List.iter (fun (s, f) ->
        let e = cpi * (s - s0) in
        let deadline = f - f0 in
        let slack = deadline - e in
        if slack < !worst then worst := slack;
        if slack < 0 && !bad = None then bad := Some (e, deadline)) rest;
    let worst = if rest = [] then max_int else !worst in
    (worst >= 0, worst, reactive, !bad)

(* ---------------------------------------------------------------------- *)
(* JS bridge.                                                              *)
(* ---------------------------------------------------------------------- *)

let lvl_str = function Emu.L0 -> "0" | Emu.L1 -> "1" | Emu.Lz -> "Z"

let run_js (src : Js.js_string Js.t) : Js.Unsafe.any =
  let coerce o = Js.Unsafe.coerce o in
  let src = Js.to_string src in
  try
    let prog = parse_program src in
    let r = Emu.run prog in
    (* unique pins used by events, sorted *)
    let pins =
      List.fold_left (fun acc (e : Emu.event) ->
          if List.mem e.pin acc then acc else e.pin :: acc) [] r.events
      |> List.sort compare
    in
    let tmax = Emu.last_time r.events in
    let events_js =
      r.events
      |> List.map (fun (e : Emu.event) ->
          object%js
            val t = e.t
            val pin = e.pin
            val v = Js.string (lvl_str e.v)
          end)
      |> Array.of_list |> Js.array
    in
    let appts_js =
      r.appts
      |> List.map (fun (d, p, v) ->
          object%js
            val delay = d
            val pin = p
            val value = v
          end)
      |> Array.of_list |> Js.array
    in
    let captures_js =
      r.captures
      |> List.map (fun (tag, data) ->
          object%js
            val tag = tag
            val kind = Js.string (if tag = 1 then "SAMPLE" else "TSTAMP")
            val data = data
          end)
      |> Array.of_list |> Js.array
    in
    let ok, slack, reactive, bad = certify prog in
    let unbounded = (slack = max_int) in
    let slack_text =
      if unbounded then "n/a (single appointment before any wait)"
      else Printf.sprintf "%d clocks" slack
    in
    let bad_js = match bad with
      | None -> Js.null
      | Some (e, d) -> Js.some (object%js
                                  val clock = e
                                  val deadline = d
                                end)
    in
    let cert_js =
      object%js
        val ok = Js.bool ok
        val reactive = Js.bool reactive
        val unbounded = Js.bool unbounded
        val slack = slack
        val slackText = Js.string slack_text
        val bad = bad_js
      end
    in
    coerce (object%js
      val ok = Js._true
      val error = Js.null
      val instructions = prog |> Array.map (fun i -> Js.string (Isa.to_string i)) |> Js.array
      val pins = pins |> Array.of_list |> Js.array
      val tmax = tmax
      val events = events_js
      val appts = appts_js
      val captures = captures_js
      val certificate = cert_js
    end)
  with
  | Parse_error msg ->
    coerce (object%js
      val ok = Js._false
      val error = Js.some (Js.string msg)
    end)
  | e ->
    coerce (object%js
      val ok = Js._false
      val error = Js.some (Js.string ("internal error: " ^ Printexc.to_string e))
    end)

(* Attach to the global object (globalThis) so the same build works in the
   browser (window.peChipRun) and under Node (global.peChipRun). *)
let () =
  Js.Unsafe.set Js.Unsafe.global (Js.string "peChipRun") (Js.wrap_callback run_js)
