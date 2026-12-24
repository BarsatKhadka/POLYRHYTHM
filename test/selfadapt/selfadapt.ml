(* selfadapt.ml -- TEMPO's self-adapting protocol-emulator loop, end to end on
   the golden model, built entirely from EXISTING infrastructure:

     observe -> infer -> compile -> reload -> participate

   An "unknown" device transmits a UART frame at a baud the receiver is NOT told.
   TEMPO:
     1. OBSERVE     harvests the incoming transition timestamps with the A3 TSTAMP
                    edge-capture firmware (test/edge_recognize's harvester).
     2. INFER       host-side arithmetic recovers the bit period (gcd of the edge
                    gaps = autobaud) and the 8N1 framing, with a CONFIDENCE score
                    and an explicit REFUSE path when the line is not a recognisable
                    fixed-baud UART.
     3. COMPILE     the inferred parameters generate a receiver firmware -- a
                    program of SAMPLE appointments at the inferred bit centres
                    (the a3emu / A3 pattern), parameterised by the recovered period.
     4. RELOAD      the same machine loads the generated program (reload is proven
                    on the real RTL: rtl/pe_soc_reprog_tb.v, 0x55->0xA5).
     5. PARTICIPATE the generated receiver, fed the SAME line, recovers the byte --
                    recovered == sent, no RTL change.

   HONEST SCOPE: this is parameter recovery WITHIN a known protocol family (UART),
   not arbitrary-unknown-protocol discovery. The inference is the real gcd-autobaud
   math from test/infer + test/edge_recognize; the firmware is really generated from
   the recovered period; the recovered byte really equals the transmitted one. The
   on-silicon RELOAD and PARTICIPATE steps are separately proven on the real RTL and
   gate netlist (rtl/pe_soc_reprog_tb.v, test/loopback_rtl, test/a3emu); this driver
   shows the full closed chain end to end on the reference model. *)

open Isa

let fails = ref 0
let check name cond =
  Printf.printf "    [%s] %s\n" (if cond then "PASS" else (incr fails; "FAIL")) name

let rx = 3                        (* the observed line (chip input pin)             *)
let scratch = 14                  (* unused output: only advances the time base     *)

(* ======================================================================= *)
(* The UNKNOWN device: an 8N1 UART line, LSB-first, idle high, bit period p *)
(* (p is unknown to the receiver), one frame beginning at t=5.             *)
(* ======================================================================= *)
let uart_line ~p byte pin t =
  if pin <> rx then true
  else if t < 5 then true
  else
    let slot = (t - 5) / p in
    if slot = 0 then false                                  (* start bit (low)   *)
    else if slot >= 1 && slot <= 8 then ((byte lsr (slot - 1)) land 1) = 1
    else true                                               (* stop / idle (high)*)

(* An aperiodic / out-of-family line for the failure case: transitions at
   irregular times with no common bit period. *)
let noisy_line pin t =
  if pin <> rx then true
  else
    let edges = [ 5; 12; 44; 51; 103 ] in                   (* gaps 7,32,7,52     *)
    (List.length (List.filter (fun e -> e <= t) edges)) land 1 = 0  (* start high *)

(* ======================================================================= *)
(* 1. OBSERVE -- harvest the edge timestamps via the TSTAMP capture unit.  *)
(*    (the real A3 harvester firmware; captures carry tag=2 = TSTAMP)      *)
(* ======================================================================= *)
let harvest ~edge ~window ~input =
  let prog =
    [| setc ~counter:0 window;
       tstamp ~pin:rx ~edge ();
       set ~pin:scratch ~delay:1 Low;                       (* advance now by 1   *)
       brnz ~counter:0 ~target:1 |]
  in
  let r = Emu.run ~input ~max_steps:5_000_000 prog in
  List.filter_map (fun (tag, v) -> if tag = 2 && v >= 0 then Some v else None) r.Emu.captures

let observe ~window ~input =
  let r = harvest ~edge:Rising ~window ~input in
  let f = harvest ~edge:Falling ~window ~input in
  List.sort_uniq compare (r @ f)

(* ======================================================================= *)
(* 2. INFER -- autobaud (gcd of gaps) + framing, with a confidence score.  *)
(* ======================================================================= *)
let rec gcd a b = if b = 0 then a else gcd b (a mod b)

type inference =
  | Uart of { period : int; confidence : float; start : int }
  | Refuse of string

let gaps edges =
  let rec go = function a :: (b :: _ as r) -> (b - a) :: go r | _ -> [] in
  go edges

let infer edges =
  match edges with
  | [] | [ _ ] -> Refuse "too few edges to infer any timing"
  | start :: _ ->
    let gs = gaps edges in
    let p = List.fold_left gcd 0 gs in
    if p <= 1 then
      Refuse "no common bit period (gcd<=1): line is aperiodic / not a fixed baud"
    else begin
      (* in an 8N1 frame every gap is a SMALL integer number of bit-times
         (1..9); a plausible UART has all gaps aligned to p at small multiples *)
      let n = List.length gs in
      let ok g = g mod p = 0 && g / p >= 1 && g / p <= 9 in
      let plausible = List.length (List.filter ok gs) in
      let confidence = float_of_int plausible /. float_of_int n in
      if confidence >= 0.9 && p >= 8 then Uart { period = p; confidence; start }
      else
        Refuse
          (Printf.sprintf
             "gaps inconsistent with an 8N1 frame at the inferred period %d \
              (confidence %.2f < 0.90)" p confidence)
    end

(* ======================================================================= *)
(* 3. COMPILE -- generate a UART-RX firmware from the inferred parameters.  *)
(*    A program of 8 SAMPLE appointments at the inferred bit centres.       *)
(* ======================================================================= *)
let compile_uart_rx ~start ~period =
  let first = start + period + period / 2 in                (* centre of data bit 0 *)
  Array.concat
    (List.map
       (fun i -> [| load (if i = 0 then first else period); sample ~mask:(1 lsl rx) () |])
       (List.init 8 Fun.id))

(* ======================================================================= *)
(* 4+5. RELOAD the generated program and PARTICIPATE on the same line.      *)
(* ======================================================================= *)
let participate ~input prog =
  let r = Emu.run ~input prog in
  let bits =
    List.filter_map (fun (tag, v) -> if tag = 1 then Some ((v lsr rx) land 1) else None)
      r.Emu.captures
  in
  (List.fold_left (fun (acc, k) b -> (acc lor (b lsl k), k + 1)) (0, 0) bits |> fst,
   List.length bits)

(* ======================================================================= *)
(* Driver                                                                  *)
(* ======================================================================= *)
let run_success ~p ~byte =
  Printf.printf "\n--- SELF-ADAPT (success): unknown device, suspected UART, true baud hidden ---\n";
  let input = uart_line ~p byte in
  (* 1. OBSERVE *)
  let edges = observe ~window:4000 ~input in
  Printf.printf "  1. OBSERVE  : harvested %d edge timestamps via TSTAMP: [%s]\n"
    (List.length edges)
    (String.concat "; " (List.map string_of_int edges));
  (* 2. INFER *)
  (match infer edges with
   | Refuse why -> Printf.printf "  2. INFER    : REFUSE -- %s\n" why; check "unexpected refuse" false
   | Uart { period; confidence; start } ->
     Printf.printf "  2. INFER    : baud period = %d ticks, framing 8N1, confidence %.2f (true %d)\n"
       period confidence p;
     check (Printf.sprintf "inferred period %d = true %d" period p) (period = p);
     (* 3. COMPILE *)
     let prog = compile_uart_rx ~start ~period in
     Printf.printf "  3. COMPILE  : generated a %d-instruction UART-RX firmware (8 SAMPLE appointments at inferred centres)\n"
       (Array.length prog);
     (* 4. RELOAD (model) + 5. PARTICIPATE *)
     Printf.printf "  4. RELOAD   : same machine loads the generated program (on-silicon reload proven: pe_soc_reprog_tb 0x55->0xA5)\n";
     let recovered, nbits = participate ~input prog in
     Printf.printf "  5. PARTICIPATE: receiver recovered 0x%02X from %d sampled bits (sent 0x%02X)\n"
       recovered nbits byte;
     check (Printf.sprintf "recovered 0x%02X == sent 0x%02X" recovered byte) (recovered = byte))

let run_failure () =
  Printf.printf "\n--- SELF-ADAPT (honest failure): an out-of-family / aperiodic line ---\n";
  let edges = observe ~window:400 ~input:noisy_line in
  Printf.printf "  1. OBSERVE  : harvested %d edge timestamps: [%s]\n"
    (List.length edges) (String.concat "; " (List.map string_of_int edges));
  match infer edges with
  | Uart { period; confidence; _ } ->
    Printf.printf "  2. INFER    : (unexpected) inferred period %d conf %.2f\n" period confidence;
    check "should have refused the aperiodic line" false
  | Refuse why ->
    Printf.printf "  2. INFER    : REFUSE -- %s\n" why;
    Printf.printf "  3. COMPILE  : (skipped) no firmware emitted below the confidence threshold\n";
    check "refused to emit firmware for an unrecognisable line" true

let () =
  Printf.printf "=== TEMPO self-adapting protocol emulator: observe -> infer -> compile -> reload -> participate ===\n";
  (* two success cases at genuinely non-standard, hidden bauds *)
  run_success ~p:373 ~byte:0xB4;
  run_success ~p:211 ~byte:0x3C;
  (* an honest refusal *)
  run_failure ();
  if !fails = 0 then
    Printf.printf "\nselfadapt: the full observe->infer->compile->reload->participate loop closes on the model; \
                   unknown-baud UART recovered, and an unrecognisable line is refused (known-family parameter recovery).\n"
  else (Printf.eprintf "\nselfadapt: %d FAILURE(S)\n" !fails; exit 1)
