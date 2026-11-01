(* replay.ml -- B9: a record / replay tool for PE-Chip sessions.

   A session is fully described by two files:
     *.fw     : the program -- one 32-bit instruction word per line (hex), exactly
                the SPI-load image format (Isa.encode / Isa.decode).
     *.trace  : the input stimulus timeline -- an idle level plus a list of edges
                "<t> <pin> <0|1>" meaning "pin takes that level from time t onward".

   Because Emu.run is a PURE function of (program, input), replaying a recorded
   session reproduces it BIT-FOR-BIT. This tool records a session, writes the two
   files, then REPLAYS from the files on a fresh Emu.run and asserts the output
   (events + RX captures + appointment stream + final PC + step count) is byte-for-
   byte identical to the recorded golden -- and that two independent replays agree
   (determinism). The program used here is an input-driven SPI-slave recogniser, so
   the output genuinely depends on the trace. *)

open Isa

let fails = ref 0
let check name c = Printf.printf "  [%s] %s\n" (if c then "PASS" else (incr fails; "FAIL")) name

(* ---------------- .fw : program image (hex words) ---------------- *)
let write_fw path (prog : Isa.t array) =
  let oc = open_out path in
  Printf.fprintf oc "# PE-Chip firmware image : one 32-bit instruction word per line\n";
  Array.iter (fun i -> Printf.fprintf oc "0x%08X  # %s\n" (Isa.encode i) (Isa.to_string i)) prog;
  close_out oc

let read_fw path =
  let ic = open_in path in
  let words = ref [] in
  (try
     while true do
       let line = input_line ic in
       let line = match String.index_opt line '#' with Some i -> String.sub line 0 i | None -> line in
       let line = String.trim line in
       if line <> "" then
         match int_of_string_opt line with
         | Some w -> words := Isa.decode w :: !words
         | None -> failwith (Printf.sprintf "replay: bad hex word %S" line)
     done
   with End_of_file -> ());
  close_in ic;
  Array.of_list (List.rev !words)

(* ---------------- .trace : input stimulus timeline ---------------- *)
type trace = { idle : bool; edges : (int * int * bool) list }  (* (t, pin, level) *)

let write_trace path tr =
  let oc = open_out path in
  Printf.fprintf oc "# PE-Chip input trace : idle level, then '<t> <pin> <0|1>' edges\n";
  Printf.fprintf oc "idle %d\n" (if tr.idle then 1 else 0);
  List.iter (fun (t, p, v) -> Printf.fprintf oc "%d %d %d\n" t p (if v then 1 else 0)) tr.edges;
  close_out oc

let read_trace path =
  let ic = open_in path in
  let idle = ref true and edges = ref [] in
  (try
     while true do
       let line = input_line ic in
       let line = match String.index_opt line '#' with Some i -> String.sub line 0 i | None -> line in
       match String.split_on_char ' ' (String.trim line) |> List.filter (fun s -> s <> "") with
       | [] -> ()
       | [ "idle"; v ] -> idle := (v = "1")
       | [ t; p; v ] -> edges := (int_of_string t, int_of_string p, v = "1") :: !edges
       | _ -> failwith (Printf.sprintf "replay: bad trace line %S" line)
     done
   with End_of_file -> ());
  close_in ic;
  { idle = !idle; edges = List.rev !edges }

(* reconstruct the Emu input function: last edge on [pin] at or before [t], else idle *)
let input_of_trace tr pin t =
  List.fold_left
    (fun acc (et, ep, ev) -> if ep = pin && et <= t then ev else acc)
    tr.idle tr.edges

(* ---------------- canonical output serialization ---------------- *)
let lvl = function Emu.L0 -> "0" | Emu.L1 -> "1" | Emu.Lz -> "Z"
let result_to_string (r : Emu.result) =
  let b = Buffer.create 4096 in
  Buffer.add_string b (Printf.sprintf "final_pc=%d steps=%d\n" r.final_pc r.steps);
  List.iter (fun e -> Buffer.add_string b (Printf.sprintf "E %d %d %s\n" e.Emu.t e.Emu.pin (lvl e.Emu.v))) r.events;
  List.iter (fun (d, p, v) -> Buffer.add_string b (Printf.sprintf "A %d %d %d\n" d p v)) r.appts;
  List.iter (fun (tag, v) -> Buffer.add_string b (Printf.sprintf "C %d %d\n" tag v)) r.captures;
  Buffer.contents b

(* ---------------- a concrete session: SPI-slave recogniser + SPI-master trace ---------------- *)
let sck = 8 and mosi = 9
let period = 100

(* recogniser firmware (reads inputs, drives recovered bits onto pins0..7) *)
let recogniser () =
  Array.concat (List.init 8 (fun k ->
      let base = k * 4 in
      [| waitpin ~pin:sck ~level:1;
         brpin ~pin:mosi ~level:0 ~target:(base + 3);
         set ~pin:k ~delay:5 High;
         waitpin ~pin:sck ~level:0 |]))

(* an SPI master driving [byte] MSB-first, rendered as an explicit edge timeline *)
let spi_master_trace byte =
  let edges = ref [] in
  for k = 0 to 7 do
    let bit = (byte lsr (7 - k)) land 1 = 1 in
    edges := (k * period, mosi, bit) :: !edges;          (* MOSI set at window start *)
    edges := (k * period + period / 2, sck, true) :: !edges;  (* SCK rising (sample) *)
    edges := ((k + 1) * period, sck, false) :: !edges    (* SCK falling *)
  done;
  { idle = true; edges = List.rev !edges }

(* oracle: recovered byte off the output events, MSB-first *)
let recovered events =
  let b = ref 0 in
  for k = 0 to 7 do
    if Emu.is_high (Emu.level_at events ~idle:Emu.L0 ~pin:k ~t:1_000_000) then b := !b lor (1 lsl (7 - k))
  done; !b

let () =
  Printf.printf "=== B9 record / replay : deterministic session reproduction ===\n";
  let byte = 0xB7 in
  let prog = recogniser () in
  let trace = spi_master_trace byte in

  (* ---- RECORD : write the two session files + run the golden pass ---- *)
  let fw_path = Filename.temp_file "pechip_" ".fw" in
  let trace_path = Filename.temp_file "pechip_" ".trace" in
  write_fw fw_path prog;
  write_trace trace_path trace;
  let golden = Emu.run ~input:(input_of_trace trace) prog in
  let golden_s = result_to_string golden in
  Printf.printf "\n  recorded session:\n";
  Printf.printf "    program : %s (%d words)\n" fw_path (Array.length prog);
  Printf.printf "    trace   : %s (idle=%d, %d edges)\n" trace_path
    (if trace.idle then 1 else 0) (List.length trace.edges);
  Printf.printf "    golden  : %d events, %d captures, %d steps, recovered byte=0x%02X\n"
    (List.length golden.Emu.events) (List.length golden.Emu.captures) golden.Emu.steps
    (recovered golden.Emu.events);

  (* ---- REPLAY : read the files back fresh and re-run ---- *)
  let prog' = read_fw fw_path in
  let trace' = read_trace trace_path in
  let replay1 = Emu.run ~input:(input_of_trace trace') prog' in
  let replay1_s = result_to_string replay1 in

  (* a second, independent replay from the same files *)
  let replay2 = Emu.run ~input:(input_of_trace (read_trace trace_path)) (read_fw fw_path) in
  let replay2_s = result_to_string replay2 in

  Printf.printf "\n  replay checks:\n";
  check "program round-trips through the .fw image (Isa.encode/decode)"
    (Array.length prog' = Array.length prog
     && Array.for_all2 (fun a b -> Isa.encode a = Isa.encode b) prog prog');
  check "replay reproduces the recorded session BIT-FOR-BIT (output identical)"
    (replay1_s = golden_s);
  check "two independent replays are identical (pure function of program+input)"
    (replay1_s = replay2_s);
  check "replayed session recovers the same payload byte"
    (recovered replay1.Emu.events = byte);
  Printf.printf "    (replayed recovered byte = 0x%02X, recorded = 0x%02X)\n"
    (recovered replay1.Emu.events) byte;

  (* a negative control: a different trace must produce a different session *)
  let other = spi_master_trace (byte lxor 0xFF) in
  let other_s = result_to_string (Emu.run ~input:(input_of_trace other) prog) in
  check "a different input trace yields a different session (determinism is on the input, not fixed)"
    (other_s <> golden_s);

  (try Sys.remove fw_path; Sys.remove trace_path with _ -> ());

  Printf.printf "\n";
  if !fails = 0 then
    Printf.printf
      "replay: a recorded .fw+.trace session replays bit-for-bit on Emu.run; two replays agree; the output is a pure function of program+input (a different trace diverges).\n"
  else (Printf.eprintf "replay: %d FAILURES\n" !fails; exit 1)
