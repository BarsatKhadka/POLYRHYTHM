(* edge_recognize_test.ml -- B1: recognisers that run PURELY from edge timestamps
   (the TSTAMP capture unit), with NO dedicated clock-recovery hardware.

   The chip arms TSTAMP repeatedly to harvest the stream of edge times on a pin
   (the hardware edge-capture FIFO). Everything else -- baud inference, mark/space
   classification, byte/code recovery -- is arithmetic on those timestamps. We show
   two classics:

     1. UART RX at an UNKNOWN baud. The decoder is NOT told the bit period; it infers
        it from the harvested edge intervals (autobaud: the gcd of the gaps is the
        bit period for a transition-rich frame), then reconstructs the byte.

     2. IR remote, NEC protocol. Decoded entirely from the mark/space DURATIONS
        between edges: the 9ms/4.5ms leading burst, then 32 bits where a short space
        is '0' and a long space is '1'; the address/command and their logical
        inverses are checked.

   The TSTAMP harvester is real firmware: a loop that arms TSTAMP, nudges the time
   base forward by a small step, and repeats, so the capture FIFO fills with the
   edge times (captures tag=2). The decode reads that FIFO. *)

open Isa

let fails = ref 0
let check name c = Printf.printf "  [%s] %s\n" (if c then "PASS" else (incr fails; "FAIL")) name

let scratch = 14             (* an unused output pin used only to advance the time base *)

(* ---- TSTAMP edge-time harvester: arm TSTAMP, step `now` by g, repeat ---- *)
let harvest ~pin ~edge ~g ~nsteps ~input =
  let prog =
    [| setc ~counter:0 nsteps;
       tstamp ~pin ~edge ();                 (* record next matching edge after `now` *)
       set ~pin:scratch ~delay:g Low;         (* advance the time base by g ticks *)
       brnz ~counter:0 ~target:1 |]
  in
  let r = Emu.run ~input ~max_steps:5_000_000 prog in
  List.filter_map (fun (tag, v) -> if tag = 2 && v >= 0 then Some v else None) r.Emu.captures
  |> List.sort_uniq compare

(* all transitions = rising edges merged with falling edges *)
let harvest_all ~pin ~g ~nsteps ~input =
  let r = harvest ~pin ~edge:Rising ~g ~nsteps ~input in
  let f = harvest ~pin ~edge:Falling ~g ~nsteps ~input in
  List.sort_uniq compare (r @ f)

(* level at [t] reconstructed from the (alternating) edge list; line starts idle *)
let level_from_edges ~idle_high edges t =
  let n = List.length (List.filter (fun e -> e <= t) edges) in
  if n land 1 = 0 then idle_high else not idle_high

let rec gcd a b = if b = 0 then a else gcd b (a mod b)

(* ======================================================================= *)
(* 1. UART RX at an UNKNOWN baud                                           *)
(* ======================================================================= *)
let rx = 3

(* the real line: 8N1, LSB-first, idle high, bit period [p] (unknown to decoder) *)
let uart_line ~p byte pin t =
  if pin <> rx then true
  else if t < 5 then true                       (* idle before the frame *)
  else
    let slot = (t - 5) / p in
    if slot = 0 then false                       (* start bit *)
    else if slot >= 1 && slot <= 8 then ((byte lsr (slot - 1)) land 1) = 1
    else true                                    (* stop / idle *)

let uart_autobaud_decode ~input =
  (* harvest every transition; step g=1 since the baud is unknown *)
  let edges = harvest_all ~pin:rx ~g:1 ~nsteps:400 ~input in
  match edges with
  | [] -> (-1, -1)
  | first :: _ ->
    (* autobaud: the bit period is the gcd of consecutive edge intervals *)
    let rec gaps = function a :: (b :: _ as r) -> (b - a) :: gaps r | _ -> [] in
    let p = List.fold_left gcd 0 (gaps edges) in
    (* first edge is the start-bit falling edge; sample data-bit centres *)
    let byte =
      List.fold_left
        (fun acc k ->
           let t = first + (k + 1) * p + p / 2 in
           let bit = if level_from_edges ~idle_high:true edges t then 1 else 0 in
           acc lor (bit lsl k))
        0 (List.init 8 Fun.id)
    in
    (p, byte)

(* ======================================================================= *)
(* 2. IR remote, NEC protocol                                             *)
(* ======================================================================= *)
(* NEC timing in ticks (microseconds / 10): mark is line-LOW (active), space HIGH *)
let lead_mark = 900 and lead_space = 450
let bit_mark = 56 and space0 = 56 and space1 = 169
let ir = 7

(* build the NEC envelope for a 32-bit payload (sent LSB-first) as (level,dur) segs,
   in forward time order: leading mark+space, 32 bits (mark + short/long space),
   then the trailing mark. *)
let nec_segments payload32 =
  let bits =
    List.concat
      (List.init 32 (fun k ->
           let bit = (payload32 lsr k) land 1 in
           [ (false, bit_mark); (true, if bit = 1 then space1 else space0) ]))
  in
  [ (false, lead_mark); (true, lead_space) ] @ bits @ [ (false, bit_mark) ]

(* the real IR line (idle high); a mark drives it low for its duration *)
let ir_line payload32 =
  let segs = nec_segments payload32 in
  let t0 = 10 in
  fun pin t ->
    if pin <> ir then true
    else if t < t0 then true
    else
      let rec walk cur = function
        | [] -> true                                  (* idle high after the frame *)
        | (lvl, dur) :: rest -> if t < cur + dur then lvl else walk (cur + dur) rest
      in
      walk t0 segs

(* decode a NEC frame from the harvested edge timestamps *)
let nec_decode ~input =
  (* min interval is the bit mark (56); step g=25 (<56) harvests every edge *)
  let edges = harvest_all ~pin:ir ~g:25 ~nsteps:600 ~input in
  let rec intervals = function a :: (b :: _ as r) -> (b - a) :: intervals r | _ -> [] in
  let iv = Array.of_list (intervals edges) in
  (* iv = [lead_mark; lead_space; mark; space; mark; space; ...; trailing_mark] *)
  if Array.length iv < 2 + 64 then None
  else begin
    let payload = ref 0 in
    for k = 0 to 31 do
      let space = iv.(2 + 2 * k + 1) in          (* the space after bit-k's mark *)
      let bit = if space > (space0 + space1) / 2 then 1 else 0 in
      payload := !payload lor (bit lsl k)
    done;
    Some !payload
  end

(* ======================================================================= *)
let () =
  Printf.printf "=== B1 edge-timestamp recognisers (TSTAMP only, no recovery HW) ===\n";

  Printf.printf "\n-- UART RX at an UNKNOWN baud (bit period inferred from edges) --\n";
  List.iter
    (fun (p, byte) ->
       let inferred, got = uart_autobaud_decode ~input:(uart_line ~p byte) in
       Printf.printf "    real P=%-3d byte=0x%02X -> inferred P=%-3d recovered=0x%02X\n"
         p byte inferred got;
       check (Printf.sprintf "UART autobaud: P=%d byte 0x%02X recovered (P inferred=%d)" p byte inferred)
         (inferred = p && got = byte))
    [ (13, 0xA5); (13, 0x33); (17, 0x5A); (23, 0x4B); (10, 0x1E) ];

  Printf.printf "\n-- IR remote, NEC protocol (decoded from mark/space durations) --\n";
  let addr = 0x04 and cmd = 0x08 in
  let payload = addr lor ((addr lxor 0xFF) lsl 8) lor (cmd lsl 16) lor ((cmd lxor 0xFF) lsl 24) in
  (match nec_decode ~input:(ir_line payload) with
   | None -> Printf.printf "    (no frame recovered)\n"; check "IR-NEC frame recovered" false
   | Some p ->
     let b0 = p land 0xFF and b1 = (p lsr 8) land 0xFF
     and b2 = (p lsr 16) land 0xFF and b3 = (p lsr 24) land 0xFF in
     Printf.printf "    NEC frame 0x%08X -> addr=0x%02X ~addr=0x%02X cmd=0x%02X ~cmd=0x%02X\n"
       p b0 b1 b2 b3;
     check "IR-NEC: address byte decoded from durations" (b0 = addr);
     check "IR-NEC: command byte decoded from durations" (b2 = cmd);
     check "IR-NEC: logical-inverse integrity (addr^~addr=0xFF, cmd^~cmd=0xFF)"
       (b0 lxor b1 = 0xFF && b2 lxor b3 = 0xFF));

  Printf.printf "\n";
  if !fails = 0 then
    Printf.printf
      "edge_recognize: UART bytes recovered at an inferred (unknown) baud and an NEC IR frame decoded, both purely from TSTAMP edge timestamps -- no dedicated clock-recovery hardware.\n"
  else (Printf.eprintf "edge_recognize: %d FAILURES\n" !fails; exit 1)
