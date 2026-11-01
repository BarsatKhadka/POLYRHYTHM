(* uart_stress_test.ml -- checklist item C1 (UART complete): a randomized stress
   suite at the EMULATOR level. Thousands of UART frames are generated from the
   one appointment-ISA across the full settings matrix (data width 5..9, parity
   {none,even,odd,mark,space}, stop bits {1,2}, random payloads) and each is read
   back by an INDEPENDENT UART receiver written from the spec -- it finds the
   start edge, samples every bit at its centre, checks parity, and recovers the
   payload. Round-trip must hold for every frame; a deliberately corrupted stop
   or parity bit must be DETECTED (not silently accepted).

   Same discipline as test/breadth{,2}: the generator uses only Isa builders
   (set_cfg/load/shift/set), runs on Emu.run, and the decoder is independent of
   the generator -- it only looks at the resulting pin waveform. *)

open Isa

let fails = ref 0
let check name c = Printf.printf "  [%s] %s\n" (if c then "PASS" else "FAIL") name; if not c then incr fails
let run p = (Emu.run p).Emu.events
let frames = ref 0   (* total frames exercised *)

(* ---- settings ---- *)
type parity = PNone | PEven | POdd | PMark | PSpace
let all_par = [ PNone; PEven; POdd; PMark; PSpace ]
let par_name = function
  | PNone -> "none" | PEven -> "even" | POdd -> "odd" | PMark -> "mark" | PSpace -> "space"
let _ = par_name

let tx = 0            (* the UART line *)
let bp = 16           (* bit period (ticks); centre sampling at bp/2 *)

let popcount v w = let c = ref 0 in for k = 0 to w - 1 do c := !c + ((v lsr k) land 1) done; !c
(* spec parity bit for value [v] of width [w] *)
let parity_bit par v w =
  match par with
  | PNone -> None
  | PEven -> Some (popcount v w land 1)          (* make total #ones even *)
  | POdd  -> Some (1 - (popcount v w land 1))    (* make total #ones odd  *)
  | PMark -> Some 1
  | PSpace -> Some 0
let has_parity = function PNone -> 0 | _ -> 1

(* ---- GENERATOR: a UART TX built from the one ISA ----
   cfg sets LSB-first + data width; load drops the payload into the shifter;
   [set] frames the start(0)/parity/stop(1) bits; [shift] streams the data bits.
   [corrupt] lets a test deliberately break the stop or parity bit. *)
let uart_tx ?(corrupt = `None) ~w ~par ~stopbits v =
  let v = v land ((1 lsl w) - 1) in
  let data = List.init w (fun _ -> shift ~pin:tx ~delay:bp ()) in
  let parity = match parity_bit par v w with
    | None -> []
    | Some b ->
      let b = (match corrupt with `Parity -> 1 - b | _ -> b) in
      [ set ~pin:tx ~delay:bp (if b = 1 then High else Low) ] in
  let stops = List.init stopbits (fun i ->
      let hi = not (corrupt = `Stop && i = 0) in   (* break the first stop bit *)
      set ~pin:tx ~delay:bp (if hi then High else Low)) in
  Array.of_list (
    [ set_cfg ~reg:Emu.cfg_shiftdir 0            (* UART is LSB-first *)
    ; set_cfg ~reg:Emu.cfg_shiftwidth w          (* data width 5..9 *)
    ; load v
    ; set ~pin:tx ~delay:bp High                 (* idle-high lead-in *)
    ; set ~pin:tx ~delay:bp Low ]                (* start bit *)
    @ data @ parity @ stops
    @ [ set ~pin:tx ~delay:bp High ])            (* trailing idle (bounds last stop / separates frames) *)

(* ---- INDEPENDENT RECEIVER (written from the spec, not the generator) ---- *)
let falling events ~pin =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = pin) events in
  let acc = ref [] and prev = ref Emu.L1 in
  List.iter (fun (e : Emu.event) ->
      if Emu.is_high !prev && not (Emu.is_high e.v) then acc := e.Emu.t :: !acc; prev := e.Emu.v) evs;
  List.rev !acc
let bit_high events ~t = Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:tx ~t)

(* decode the single frame whose start edge is at [t0]; returns None on a
   framing (stop) or parity error -- i.e. the receiver never silently accepts. *)
let decode_frame events ~w ~par ~stopbits ~t0 =
  let centre k = t0 + bp * k + bp / 2 in
  let start_ok = not (bit_high events ~t:(centre 0)) in           (* start must read low *)
  let v = ref 0 in
  for k = 0 to w - 1 do
    if bit_high events ~t:(centre (k + 1)) then v := !v lor (1 lsl k)  (* LSB-first *)
  done;
  let pbit = has_parity par in
  let parity_ok = match par with
    | PNone -> true
    | _ ->
      let got = if bit_high events ~t:(centre (w + 1)) then 1 else 0 in
      (match parity_bit par !v w with Some exp -> got = exp | None -> true) in
  let stop_ok =
    let ok = ref true in
    for s = 0 to stopbits - 1 do
      if not (bit_high events ~t:(centre (w + 1 + pbit + s))) then ok := false
    done; !ok in
  if start_ok && parity_ok && stop_ok then Some !v else None

(* scan a whole waveform: lock onto each start edge, decode, resynchronise past
   the frame window, repeat -- so one receiver handles single and back-to-back. *)
let decode_all events ~w ~par ~stopbits =
  let frame_bits = 1 + w + has_parity par + stopbits in
  let fl = Array.of_list (falling events ~pin:tx) in
  let n = Array.length fl in
  let out = ref [] and i = ref 0 in
  while !i < n do
    let t0 = fl.(!i) in
    out := decode_frame events ~w ~par ~stopbits ~t0 :: !out;
    let frame_end = t0 + bp * frame_bits in
    incr i;
    while !i < n && fl.(!i) < frame_end do incr i done  (* skip intra-frame fallings *)
  done;
  List.rev !out

(* ---- runner ---- *)
let () =
  Random.init 0x5EED;
  Printf.printf "=== UART stress suite (C1): frames from the one ISA, independent receiver ===\n";

  (* 1. Settings matrix: every (width, parity, stop) x several random payloads *)
  let widths = [ 5; 6; 7; 8; 9 ] and stops_set = [ 1; 2 ] in
  let per_combo = 24 in
  let matrix_ok = ref true and combos = ref 0 in
  List.iter (fun w ->
      List.iter (fun par ->
          List.iter (fun stopbits ->
              incr combos;
              let ok = ref true in
              for _ = 1 to per_combo do
                let v = Random.int (1 lsl w) in
                incr frames;
                let got = decode_all (run (uart_tx ~w ~par ~stopbits v)) ~w ~par ~stopbits in
                if got <> [ Some v ] then ok := false
              done;
              if not !ok then matrix_ok := false)
            stops_set)
        all_par)
    widths;
  check (Printf.sprintf "settings matrix: %d combos x %d payloads round-trip" !combos per_combo) !matrix_ok;

  (* 2. Random fuzz: thousands of random (settings + payload) frames *)
  let fuzz_n = 4000 in
  let fuzz_ok = ref 0 in
  for _ = 1 to fuzz_n do
    let w = 5 + Random.int 5 in
    let par = List.nth all_par (Random.int 5) in
    let stopbits = 1 + Random.int 2 in
    let v = Random.int (1 lsl w) in
    incr frames;
    if decode_all (run (uart_tx ~w ~par ~stopbits v)) ~w ~par ~stopbits = [ Some v ] then incr fuzz_ok
  done;
  check (Printf.sprintf "random fuzz: %d/%d frames round-trip" !fuzz_ok fuzz_n) (!fuzz_ok = fuzz_n);

  (* 3. Back-to-back: two frames in one program, both decode *)
  let w = 8 and par = POdd and stopbits = 1 in
  let a = 0x3C and b = 0xA7 in
  let prog = Array.append (uart_tx ~w ~par ~stopbits a) (uart_tx ~w ~par ~stopbits b) in
  frames := !frames + 2;
  let b2b = decode_all (run prog) ~w ~par ~stopbits in
  check (Printf.sprintf "back-to-back two frames: 0x%02X,0x%02X -> %s" a b
           (String.concat ","
              (List.map (function Some x -> Printf.sprintf "0x%02X" x | None -> "ERR") b2b)))
    (b2b = [ Some a; Some b ]);

  (* 4. Error detection: a corrupted stop or parity bit must be FLAGGED *)
  let corrupt_stop_ok = ref true and corrupt_par_ok = ref true in
  List.iter (fun w ->
      List.iter (fun stopbits ->
          let v = Random.int (1 lsl w) in
          incr frames;
          (* broken stop bit, parity=none so only framing can catch it *)
          if decode_all (run (uart_tx ~corrupt:`Stop ~w ~par:PNone ~stopbits v)) ~w ~par:PNone ~stopbits
             <> [ None ] then corrupt_stop_ok := false;
          (* flipped parity bit under even parity *)
          incr frames;
          if decode_all (run (uart_tx ~corrupt:`Parity ~w ~par:PEven ~stopbits v)) ~w ~par:PEven ~stopbits
             <> [ None ] then corrupt_par_ok := false)
        stops_set)
    widths;
  check "framing error (corrupt stop bit) detected, not silently accepted" !corrupt_stop_ok;
  check "parity error (flipped parity bit) detected, not silently accepted" !corrupt_par_ok;

  Printf.printf "  total frames exercised: %d\n" !frames;
  if !fails = 0 then
    Printf.printf "uart_stress: C1 UART complete -- %d frames across %d (width x parity x stop) combos \
                   all round-trip from the one ISA + independent receiver; framing/parity errors detected.\n"
      !frames !combos
  else (Printf.eprintf "uart_stress: %d FAILED\n" !fails; exit 1)
