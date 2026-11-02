(* match_respond_test.ml -- A10: a match-and-respond address filter, built from
   the frozen ISA only and run on the golden emulator.

   The chip RECEIVES a byte on an input line, COMPARES it to a target "address",
   and BRANCHES: on a match it emits a response frame; on a mismatch it stays
   silent. This is the core of "match a USB device address / an Ethernet MAC and
   respond only on match" -- minus the full packet-buffer SRAM (noted below).

   Mechanism, honest to the ISA:
     - RECEIVE + ALIGN: `load delay; sample rx` walks the time base to each UART
       bit centre and captures pin_in[rx] into the RX FIFO (the RX->datapath path).
     - COMPARE + BRANCH: the ISA's only data-dependent branch is BRPIN (branch on
       a live pin) / WAITPIN; BRNZ is a bounded-loop counter, not a data compare.
       So the per-bit compare routes through BRPIN on the RX pin: at each aligned
       bit centre, `brpin rx (1-expected_bit) -> SILENT` jumps to the silent exit
       the instant any received bit differs from the target address bit. Fall
       through all 8 checks == full-byte match.
     - RESPOND (uses RXLD + BRNZ): on a match, echo the received address back out
       as a UART frame -- `setc c0 7; LOOP: rxld; shift resp; brnz c0 ->LOOP` pops
       each received bit from the RX FIFO into the accumulator (RXLD) and shifts it
       onto the response pin, a BRNZ-counted 8-bit loop. This is the subtract-to-
       counter + branch idiom the checklist calls for, here as the response's bit
       iterator; the data-dependent decision is the BRPIN compare above.

   Asserted: match -> response present AND the responded byte == the target;
   no-match -> ZERO edges on the response pin (silent).

   Remaining add (noted, not built): a packet-buffer SRAM so the matched payload
   after the address can be stored/forwarded. The address-match + respond/stay-
   silent decision -- the part that makes the node a selective listener -- is here;
   the SRAM is the datapath buffer behind it (see docs/sram-solution.md). *)

open Isa

let fails = ref 0
let check name c = Printf.printf "    [%s] %s\n" (if c then "PASS" else (incr fails; "FAIL")) name

(* ---- pins / timing ---- *)
let rx = 0        (* received line (input) *)
let resp = 8      (* response line (output) *)
let p = 16        (* UART bit period *)

(* 8N1 LSB-first input line carrying [byte]; start bit at slot 0, idle high. *)
let uart_line byte pin t =
  if pin <> rx || t < 0 then true
  else
    let slot = t / p in
    if slot = 0 then false
    else if slot >= 1 && slot <= 8 then ((byte lsr (slot - 1)) land 1) = 1
    else true

(* ---- firmware: receive 8 bits, compare to [target], respond on full match ---- *)
(* layout (fixed): recv/compare = 8 * [load; sample; brpin] = 24 instrs (0..23);
   respond = 6 instrs (24..29); total = 30; SILENT = 30 (off the end); the echo
   loop body (rxld) is at index 26. *)
let silent = 30
let loop = 26

let firmware target =
  let recv_compare =
    List.concat
      (List.init 8 (fun k ->
           let d = if k = 0 then p + p / 2 else p in
           let expected = (target lsr k) land 1 in
           [ load d;
             sample ~mask:(1 lsl rx) ();
             brpin ~pin:rx ~level:(1 - expected) ~target:silent ]))
  in
  let respond =
    [ set ~pin:resp ~delay:p Low;          (* 24: response UART start bit *)
      setc ~counter:0 7;                   (* 25: 8 data bits = 1 + 7 *)
      rxld ();                             (* 26: acc <- next received bit (RX->datapath) *)
      shift ~pin:resp ~delay:p ();         (* 27: drive it onto resp, LSB-first *)
      brnz ~counter:0 ~target:loop;        (* 28: -> 26 *)
      set ~pin:resp ~delay:p High ]        (* 29: response stop bit *)
  in
  let prog = Array.of_list (recv_compare @ respond) in
  assert (Array.length prog = silent);
  prog

(* ---- independent output oracle: decode the UART response on [resp] ---- *)
let uart_out_decode events ~pin ~nbits =
  let falls =
    List.filter (fun e -> e.Emu.pin = pin && e.Emu.v = Emu.L0) events
    |> List.stable_sort (fun a b -> compare a.Emu.t b.Emu.t)
  in
  match falls with
  | [] -> None
  | start :: _ ->
    let t0 = start.Emu.t in
    let bit k =
      let t = t0 + (k + 1) * p + p / 2 in
      if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin ~t) then 1 else 0
    in
    Some (List.fold_left (fun acc k -> acc lor (bit k lsl k)) 0 (List.init nbits Fun.id))

(* reconstruct the byte the chip RECEIVED from its own RX capture stream *)
let recognised captures =
  List.filter (fun (tag, _) -> tag = 1) captures
  |> List.mapi (fun k (_, v) -> ((v lsr rx) land 1) lsl k)
  |> List.fold_left ( lor ) 0

let resp_events events = List.filter (fun e -> e.Emu.pin = resp) events

let scenario label ~target ~sent =
  let r = Emu.run ~input:(uart_line sent) (firmware target) in
  let got = recognised r.Emu.captures in
  let evs = resp_events r.Emu.events in
  let decoded = uart_out_decode r.Emu.events ~pin:resp ~nbits:8 in
  let is_match = (sent = target) in
  Printf.printf "  %s: target=0x%02X sent=0x%02X  chip-recognised=0x%02X  resp-edges=%d  resp-decoded=%s\n"
    label target sent got (List.length evs)
    (match decoded with Some v -> Printf.sprintf "0x%02X" v | None -> "<silent>");
  if is_match then begin
    (* full byte sampled only on the match path; a mismatch bails at the first
       differing bit (BRPIN -> SILENT), so reception is intentionally truncated. *)
    check (Printf.sprintf "%s: chip recognised the full sent byte (RX path)" label) (got = sent);
    check (Printf.sprintf "%s: MATCH -> response emitted" label) (evs <> []);
    check (Printf.sprintf "%s: MATCH -> responded byte = target 0x%02X" label target)
      (decoded = Some target)
  end else begin
    check (Printf.sprintf "%s: NO-MATCH -> SILENT (zero response edges)" label) (evs = []);
    check (Printf.sprintf "%s: NO-MATCH -> nothing decoded on resp" label) (decoded = None)
  end

let () =
  Printf.printf "=== A10 match-and-respond address filter (emulator, frozen ISA) ===\n";

  (* USB-style 7-bit device address (bit7 = 0), e.g. address 0x2B *)
  Printf.printf "\n-- USB-style device address 0x2B (7-bit) on rx=pin%d, respond on pin%d --\n" rx resp;
  scenario "USB   match   " ~target:0x2B ~sent:0x2B;
  scenario "USB   no-match" ~target:0x2B ~sent:0x2A;  (* one bit (LSB) differs *)
  scenario "USB   no-match" ~target:0x2B ~sent:0x6B;  (* a high bit differs *)

  (* Ethernet-MAC-style first octet, e.g. 0x02 (locally-administered unicast) *)
  Printf.printf "\n-- Ethernet-MAC-style first octet 0x02 on rx=pin%d, respond on pin%d --\n" rx resp;
  scenario "MAC   match   " ~target:0x02 ~sent:0x02;
  scenario "MAC   no-match" ~target:0x02 ~sent:0x03;
  scenario "MAC   no-match" ~target:0x02 ~sent:0xFF;

  Printf.printf "\n";
  if !fails = 0 then
    Printf.printf
      "match_respond: receives a byte, compares to the target address, and responds ONLY on a full match (USB 0x2B and Ethernet-MAC 0x02 both filtered correctly); no-match stays silent. Remaining add: packet-buffer SRAM for the matched payload.\n"
  else (Printf.eprintf "match_respond: %d FAILURES\n" !fails; exit 1)
