(* pec_core.ml -- the shared backend for `pec`, the one unified PE-Chip tool
   that goes source -> certified loadable image (D1).

   Everything here is a pure function of isa.ml (the Layer-0 keystone):
     - a textual-assembly PARSER (-> Isa.t array)        : [assemble_string]
     - the schedulability CERTIFIER (A2, copied from the schedcert tool's
       logic so the image a load path consumes is always certified) : [certify]
     - a DISASSEMBLER whose output re-parses (round-trip)  : [dis_line]
     - the 32-bit-word hex image reader/writer (one word/line, matching the
       rtl SPI load format in rtl/pe_soc_a3_tb.v)         : [read_hex] / [to_hex]

   The executable (pec.ml) and the example round-trip test both link against
   this, so the CLI and the test can never disagree about the semantics. *)

open Isa

(* ----------------------------------------------------------------- *)
(* assembler                                                          *)
(* ----------------------------------------------------------------- *)

exception Parse_error of string

let err lineno fmt =
  Printf.ksprintf (fun s -> raise (Parse_error (Printf.sprintf "line %d: %s" lineno s))) fmt

(* a line becomes a token list: drop everything after '#', turn commas/tabs
   into spaces, split on whitespace, drop empties. *)
let tokens_of_line line =
  let line =
    match String.index_opt line '#' with
    | Some i -> String.sub line 0 i
    | None -> line
  in
  let buf = Bytes.of_string line in
  Bytes.iteri
    (fun i c -> match c with ',' | '\t' | '\r' -> Bytes.set buf i ' ' | _ -> ())
    buf;
  Bytes.to_string buf |> String.split_on_char ' ' |> List.filter (fun s -> s <> "")

(* strip an optional one-letter/word prefix off a register-ish token:
   "p5"->5, "5"->5, "c1"->1, "cfg0"->0 *)
let strip_prefix pfx tok =
  let lp = String.length pfx and lt = String.length tok in
  if lt >= lp && String.lowercase_ascii (String.sub tok 0 lp) = pfx then
    String.sub tok lp (lt - lp)
  else tok

let int_of lineno what tok =
  try int_of_string tok
  with _ -> err lineno "expected an integer for %s, got %S" what tok

let parse_pin lineno tok = int_of lineno "pin" (strip_prefix "p" tok)
let parse_ctr lineno tok = int_of lineno "counter" (strip_prefix "c" tok)

let parse_value lineno tok =
  match String.uppercase_ascii tok with
  | "0" | "L" | "LOW" -> Low
  | "1" | "H" | "HIGH" -> High
  | "Z" | "HIZ" -> HiZ
  | _ -> err lineno "bad SET value %S (want 0 | 1 | Z)" tok

let parse_mode lineno tok =
  match String.uppercase_ascii tok with
  | "DRIVE" -> Drive
  | "HIZ" | "RELEASE" -> Release
  | _ -> err lineno "bad SETM mode %S (want DRIVE | HIZ)" tok

let parse_edge lineno tok =
  match String.lowercase_ascii tok with
  | "rising" | "rise" | "r" | "1" -> Rising
  | "falling" | "fall" | "f" | "0" -> Falling
  | _ -> err lineno "bad TSTAMP edge %S (want rising | falling)" tok

(* pull an optional keyword flag (case-insensitive) out of a token list *)
let take_flag name toks =
  let lname = String.lowercase_ascii name in
  let found = ref false in
  let rest =
    List.filter
      (fun t -> if String.lowercase_ascii t = lname then (found := true; false) else true)
      toks
  in
  (!found, rest)

(* One parsed instruction line, kept symbolic so a second pass can resolve
   label targets once every label's address is known. *)
type raw = { lineno : int; mnem : string; args : string list }

(* pass 1: collect label -> instruction-index and the raw instruction lines *)
let parse_lines lines =
  let labels = Hashtbl.create 16 in
  let raws = ref [] in
  let idx = ref 0 in
  List.iteri
    (fun i line ->
      let lineno = i + 1 in
      let toks = tokens_of_line line in
      (* leading labels: tokens ending in ':' name the next instruction's addr *)
      let rec eat = function
        | t :: rest when String.length t > 0 && t.[String.length t - 1] = ':' ->
          let name = String.sub t 0 (String.length t - 1) in
          if Hashtbl.mem labels name then err lineno "duplicate label %S" name;
          Hashtbl.replace labels name !idx;
          eat rest
        | rest -> rest
      in
      match eat toks with
      | [] -> ()
      | mnem :: args ->
        raws := { lineno; mnem = String.uppercase_ascii mnem; args } :: !raws;
        incr idx)
    lines;
  (Hashtbl.fold (fun k v a -> (k, v) :: a) labels [], List.rev !raws)

let resolve_target labels lineno tok =
  match List.assoc_opt tok labels with
  | Some i -> i
  | None -> (
    try int_of_string tok
    with _ -> err lineno "unknown label / bad branch target %S" tok)

(* pass 2: encode one raw instruction to an Isa.t *)
let encode_raw labels r =
  let ln = r.lineno in
  let nth what = function
    | Some x -> x
    | None -> err ln "%s: missing operand (%s)" r.mnem what
  in
  let arg n = List.nth_opt r.args n in
  match r.mnem with
  | "LOAD" -> load (int_of ln "immediate" (nth "imm" (arg 0)))
  | "SET" -> (
    let a0 = nth "pin" (arg 0) in
    if String.length a0 >= 3 && String.lowercase_ascii (String.sub a0 0 3) = "cfg" then
      set_cfg ~reg:(int_of ln "cfg reg" (strip_prefix "cfg" a0))
        (int_of ln "cfg imm" (nth "imm" (arg 1)))
    else begin
      let chain, rest = take_flag "chain" r.args in
      let pin = parse_pin ln (List.nth rest 0) in
      let value = parse_value ln (nth "value" (List.nth_opt rest 1)) in
      let delay = match List.nth_opt rest 2 with Some d -> int_of ln "delay" d | None -> 0 in
      set ~delay ~chain ~pin value
    end)
  | "SHIFT" ->
    let chain, rest = take_flag "chain" r.args in
    let pin = parse_pin ln (nth "pin" (List.nth_opt rest 0)) in
    let delay = match List.nth_opt rest 1 with Some d -> int_of ln "delay" d | None -> 0 in
    shift ~delay ~chain ~pin ()
  | "SETC" ->
    let counter = parse_ctr ln (nth "counter" (arg 0)) in
    setc ~counter (int_of ln "count" (nth "count" (arg 1)))
  | "BRNZ" ->
    let counter = parse_ctr ln (nth "counter" (arg 0)) in
    brnz ~counter ~target:(resolve_target labels ln (nth "target" (arg 1)))
  | "BRPIN" ->
    let pin = parse_pin ln (nth "pin" (arg 0)) in
    let level = int_of ln "level" (nth "level" (arg 1)) in
    brpin ~pin ~level ~target:(resolve_target labels ln (nth "target" (arg 2)))
  | "WAITPIN" ->
    let pin = parse_pin ln (nth "pin" (arg 0)) in
    let level = int_of ln "level" (nth "level" (arg 1)) in
    waitpin ~pin ~level
  | "SETM" ->
    let chain, rest = take_flag "chain" r.args in
    let mask = int_of ln "mask" (nth "mask" (List.nth_opt rest 0)) in
    let mode = match List.nth_opt rest 1 with Some m -> parse_mode ln m | None -> Drive in
    setm ~chain ~mask ~mode ()
  | "SAMPLE" -> sample ~mask:(int_of ln "mask" (nth "mask" (arg 0))) ()
  | "TSTAMP" ->
    let pin = parse_pin ln (nth "pin" (arg 0)) in
    let edge = parse_edge ln (nth "edge" (arg 1)) in
    tstamp ~pin ~edge ()
  | m -> err ln "unknown mnemonic %S" m

let assemble_string src =
  let lines = String.split_on_char '\n' src in
  let labels, raws = parse_lines lines in
  List.map (encode_raw labels) raws |> Array.of_list

let assemble_file path =
  let ic = open_in_bin path in
  let n = in_channel_length ic in
  let s = really_input_string ic n in
  close_in ic;
  assemble_string s

(* ----------------------------------------------------------------- *)
(* schedulability certificate (A2) -- logic copied from               *)
(* test/schedcert/schedcert.ml so an emitted image is always certified *)
(* ----------------------------------------------------------------- *)

let cpi = 2 (* clocks per instruction: two-phase fetch *)

(* walk real control flow; return (exec-step, fire-time) per appointment and
   whether a WAITPIN made timing input-dependent from that point on.

   This copies the schedcert.ml A2 trace (two-phase fetch, SET/SHIFT advance the
   time base by their delay, SETM/Output is a zero-delay write at the cursor) and
   extends it to model the A3 input appointments exactly as emu.ml does, so an
   input-appointment program (SAMPLE/TSTAMP) is certified correctly rather than
   spuriously rejected: LOAD stages the accumulator; a SAMPLE advances the time
   base by the staged delay and is itself a deadline-bearing appointment; a TSTAMP
   arms a parallel edge watcher (no time-base advance, not a sequencer deadline). *)
let trace prog =
  let pc = ref 0 and now = ref 0 and steps = ref 0 and ca = ref 0 and cb = ref 0 in
  let acc = ref 0 in
  let emits = ref [] and reactive = ref false and guard = ref 0 in
  (try
     while !guard < 1_000_000 do
       incr guard;
       if !pc < 0 || !pc >= Array.length prog then raise Exit;
       let i = prog.(!pc) in
       incr steps;
       match i.op with
       | LOAD -> acc := i.operand; incr pc
       | SET when is_cfg i -> incr pc
       | SET | SHIFT ->
         emits := (!steps, !now) :: !emits;
         now := !now + i.operand;
         incr pc
       | SETC ->
         (if ctr_sel i = 1 then cb else ca) := i.operand;
         incr pc
       | BRNZ ->
         let sel = ctr_sel i in
         let c = if sel = 1 then !cb else !ca in
         if c = 0 then incr pc
         else ((if sel = 1 then cb := c - 1 else ca := c - 1); pc := i.operand)
       | BRPIN -> incr pc (* static: fall through *)
       | SETM -> (
         match setm_kind i with
         | Output -> emits := (!steps, !now) :: !emits; incr pc
         | Sample ->
           now := !now + (!acc land 0xFFFF);        (* LOAD-staged delay (emu.ml) *)
           emits := (!steps, !now) :: !emits;
           incr pc
         | Tstamp -> incr pc                          (* parallel watcher; no deadline *)
         | RxLoad -> incr pc)                         (* pop RX->acc; no appointment/deadline *)
       | CRC -> incr pc                              (* arithmetic verb; no appointment/deadline *)
       | WAITPIN -> reactive := true; raise Exit
     done
   with Exit -> ());
  (List.rev !emits, !reactive)

(* (ok, min_slack, reactive, offending (produced-clock, deadline-tick)) *)
let certify prog =
  let emits, reactive = trace prog in
  match emits with
  | [] -> (true, max_int, reactive, None)
  | (s0, f0) :: rest ->
    let worst = ref max_int and bad = ref None in
    List.iter
      (fun (s, f) ->
        let e = cpi * (s - s0) in
        let deadline = f - f0 in
        let slack = deadline - e in
        if slack < !worst then worst := slack;
        if slack < 0 && !bad = None then bad := Some (e, deadline))
      rest;
    let worst = if rest = [] then max_int else !worst in
    (worst >= 0, worst, reactive, !bad)

(* ----------------------------------------------------------------- *)
(* disassembler -- output is valid `pec asm` input (true round-trip)  *)
(* ----------------------------------------------------------------- *)

let dis_line t =
  let chain_s = if chain t then " chain" else "" in
  match t.op with
  | LOAD -> Printf.sprintf "LOAD %d" t.operand
  | SET when is_cfg t -> Printf.sprintf "SET cfg%d %d" t.pin t.operand
  | SET ->
    let v = match value_bits t with 0 -> "0" | 1 -> "1" | 2 -> "Z" | _ -> "0" in
    Printf.sprintf "SET p%d %s %d%s" t.pin v t.operand chain_s
  | SHIFT -> Printf.sprintf "SHIFT p%d %d%s" t.pin t.operand chain_s
  | SETC -> Printf.sprintf "SETC c%d %d" (ctr_sel t) t.operand
  | BRNZ -> Printf.sprintf "BRNZ c%d %d" (ctr_sel t) t.operand
  | BRPIN -> Printf.sprintf "BRPIN p%d %d %d" t.pin (level t) t.operand
  | WAITPIN -> Printf.sprintf "WAITPIN p%d %d" t.pin (level t)
  | CRC -> Printf.sprintf "CRC %s" (match crc_mode t with 0 -> "INIT" | 1 -> "FEED" | 2 -> "READ" | _ -> "?")
  | SETM -> (
    match setm_kind t with
    | Sample -> Printf.sprintf "SAMPLE 0x%04X" t.operand
    | Tstamp ->
      (* operand is a one-hot mask; recover the pin index *)
      let pin = ref 0 in
      for p = 0 to 15 do if (t.operand lsr p) land 1 = 1 then pin := p done;
      Printf.sprintf "TSTAMP p%d %s" !pin (if t.flags land 1 = 1 then "rising" else "falling")
    | RxLoad -> "RXLD"
    | Output ->
      Printf.sprintf "SETM 0x%04X %s%s" t.operand
        (if t.flags land 0b11 = 2 then "HIZ" else "DRIVE")
        chain_s)

(* ----------------------------------------------------------------- *)
(* 32-bit-word hex image (one word per line; '#' comments allowed)     *)
(* ----------------------------------------------------------------- *)

let read_hex path =
  let ic = open_in path in
  let words = ref [] in
  (try
     while true do
       let line = input_line ic in
       let line =
         match String.index_opt line '#' with
         | Some i -> String.sub line 0 i
         | None -> line
       in
       let line = String.trim line in
       if line <> "" then begin
         let hex = if String.length line > 2 && String.sub line 0 2 = "0x" then line
                   else "0x" ^ line in
         match int_of_string_opt hex with
         | Some w -> words := w :: !words
         | None -> failwith (Printf.sprintf "bad hex word %S in %s" line path)
       end
     done
   with End_of_file -> ());
  close_in ic;
  Array.of_list (List.rev !words)

let word_strings prog = Array.to_list prog |> List.map (fun t -> Printf.sprintf "%08X" (encode t))
