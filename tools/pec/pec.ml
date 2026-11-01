(* pec.ml -- PE-Chip compiler/loader CLI (D1).

   One unified tool: protocol source (.pasm) -> certified loadable image.

     pec asm     <prog.pasm>              assemble to 32-bit hex words (stdout)
     pec certify <prog.pasm>              run the A2 schedulability certificate
     pec build   <prog.pasm> -o <img.hex> assemble + certify + emit (REFUSES if
                                          the certificate fails -> every emitted
                                          image is certified timely)
     pec dis     <image.hex>              disassemble back (round-trip check)
     pec run     <prog.pasm>              emulate; print the waveform/events

   The load format (one 32-bit word per line) is what host/pec_load.py feeds
   to the Verilated chip over SPI (H2), matching rtl/pe_soc_a3_tb.v. *)

let prog_name = "pec"

let usage () =
  prerr_string
    ("usage:\n"
   ^ "  " ^ prog_name ^ " asm     <prog.pasm>\n"
   ^ "  " ^ prog_name ^ " certify <prog.pasm>\n"
   ^ "  " ^ prog_name ^ " build   <prog.pasm> -o <image.hex>\n"
   ^ "  " ^ prog_name ^ " dis     <image.hex>\n"
   ^ "  " ^ prog_name ^ " run     <prog.pasm>\n");
  exit 2

let slack_str = function
  | s when s = max_int -> "n/a (no constrained appointment)"
  | s -> Printf.sprintf "%d clocks" s

(* print the certificate; return true iff the image may be emitted *)
let print_certificate prog =
  let ok, slack, reactive, bad = Pec_core.certify prog in
  (match bad with
   | Some (e, d) ->
     Printf.printf
       "  A2 VIOLATED: an appointment is produced at clock %d but its deadline is tick %d\n"
       e d
   | None -> ());
  let tag = if reactive then " (reactive: certified up to the WAITPIN)" else "" in
  Printf.printf "  worst-case runway slack = %s%s\n" (slack_str slack) tag;
  Printf.printf "  %s\n" (if ok then "PASS: schedulable (A2 holds)" else "REJECT: NOT timely");
  ok

let load_prog path =
  try Pec_core.assemble_file path
  with
  | Pec_core.Parse_error m -> Printf.eprintf "%s: %s: %s\n" prog_name path m; exit 1
  | Sys_error m -> Printf.eprintf "%s: %s\n" prog_name m; exit 1

let cmd_asm path =
  let prog = load_prog path in
  List.iter print_endline (Pec_core.word_strings prog)

let cmd_certify path =
  let prog = load_prog path in
  Printf.printf "=== pec certify %s ===\n" path;
  let ok = print_certificate prog in
  if not ok then exit 1

let cmd_build path out =
  let prog = load_prog path in
  Printf.printf "=== pec build %s ===\n" path;
  let ok = print_certificate prog in
  if not ok then begin
    flush stdout;
    Printf.eprintf
      "%s: refusing to emit %s -- the schedulability certificate failed (an uncertified image is never written)\n"
      prog_name out;
    exit 1
  end;
  let oc = open_out out in
  Printf.fprintf oc "# pec certified image: %s (%d words)\n" path (Array.length prog);
  Printf.fprintf oc "# A2 schedulability certificate: PASS\n";
  List.iter (fun w -> Printf.fprintf oc "%s\n" w) (Pec_core.word_strings prog);
  close_out oc;
  Printf.printf "  wrote certified image -> %s (%d words)\n" out (Array.length prog)

let cmd_dis path =
  let words =
    try Pec_core.read_hex path
    with Sys_error m | Failure m -> Printf.eprintf "%s: %s\n" prog_name m; exit 1
  in
  Array.iteri
    (fun i w ->
      let t = Isa.decode w in
      (* round-trip self-check: re-encoding the disassembly must reproduce the word *)
      let rt = Isa.encode t in
      let mark = if rt = w then "" else "   # !! round-trip mismatch" in
      Printf.printf "%3d: %08X  %s%s\n" i w (Pec_core.dis_line t) mark)
    words

let cmd_run path =
  let prog = load_prog path in
  let r = Emu.run prog in
  Printf.printf "=== pec run %s ===\n" path;
  Printf.printf "events (t, pin, level) -- the pin waveform:\n";
  List.iter
    (fun (e : Emu.event) ->
      let v = match e.v with Emu.L0 -> "0" | Emu.L1 -> "1" | Emu.Lz -> "Z" in
      Printf.printf "  t=%-6d p%-2d = %s\n" e.t e.pin v)
    r.events;
  if r.captures <> [] then begin
    Printf.printf "captures (RX stream):\n";
    List.iter
      (fun (tag, data) ->
        let name = match tag with 1 -> "SAMPLE" | 2 -> "TSTAMP" | _ -> "?" in
        Printf.printf "  %-7s 0x%04X (%d)\n" name data data)
      r.captures
  end;
  Printf.printf "steps=%d final_pc=%d events=%d captures=%d\n"
    r.steps r.final_pc (List.length r.events) (List.length r.captures)

let () =
  let argv = Sys.argv in
  if Array.length argv < 2 then usage ();
  match argv.(1) with
  | "asm" when Array.length argv = 3 -> cmd_asm argv.(2)
  | "certify" when Array.length argv = 3 -> cmd_certify argv.(2)
  | "dis" when Array.length argv = 3 -> cmd_dis argv.(2)
  | "run" when Array.length argv = 3 -> cmd_run argv.(2)
  | "build" ->
    (* pec build <prog.pasm> -o <image.hex> *)
    let src = ref None and out = ref None in
    let i = ref 2 in
    while !i < Array.length argv do
      (match argv.(!i) with
       | "-o" when !i + 1 < Array.length argv -> out := Some argv.(!i + 1); incr i
       | "-o" -> usage ()
       | s when !src = None -> src := Some s
       | _ -> usage ());
      incr i
    done;
    (match (!src, !out) with
     | Some s, Some o -> cmd_build s o
     | _ -> usage ())
  | _ -> usage ()
