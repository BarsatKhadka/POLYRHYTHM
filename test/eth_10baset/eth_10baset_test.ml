(* eth_10baset_test.ml -- C6: 10BASE-T (10 Mbit/s Ethernet) built AS FIRMWARE on
   the one appointment-ISA datapath, decoded by wholly independent oracles.

   Thesis check (methodology.md Layer 4/5): a protocol is firmware on the timed
   datapath -- here the chip Manchester-encodes an Ethernet frame onto a line pin
   through the ISA (SET per half-bit), and a separate model reads the waveform
   back to a frame: preamble-lock, Manchester-decode, FCS check, field extract.

   What this file proves (SIM-ONLY -- see the honesty note at the bottom and the
   printed banner):
     1. Manchester (IEEE 802.3) encode/decode -- pure fns, round-trip over random
        bitstreams. Convention (documented): a 0 bit = HIGH-then-LOW half-bits
        (high->low mid-bit transition); a 1 bit = LOW-then-HIGH (low->high mid-bit
        transition). Mid-bit transition direction carries the bit.
     2. CRC32 (Ethernet FCS): poly 0x04C11DB7, reflected (0xEDB88320), init
        0xFFFFFFFF, xorout 0xFFFFFFFF -- validated against the catalog vector
        CRC32("123456789")=0xCBF43926 and the receiver residue (0xDEBB20E3 in the
        reflected register; its bit-reversal 0xC704DD7B is the classic MSB-first
        Ethernet residue), plus single-bit-error detection.
     3. Framing: 7x 0x55 preamble + 0xD5 SFD + dst/src MAC + ethertype +
        payload (MIN-FRAME PAD to 60 bytes before FCS) + FCS. Emitted via the ISA
        (Manchester on a pin); an independent decoder preamble-locks on the SFD,
        Manchester-decodes, checks FCS and extracts MAC/ethertype/payload. Plus
        link (idle) pulses (NLP) recognised as isolated pulses, not a frame.
     4. RX clock recovery from EDGE TIMESTAMPS (ties to A3 TSTAMP / B1): a second
        decoder recovers the bit clock from the mid-bit transitions ONLY (median
        inter-edge interval), with no presupplied clock or phase, and decodes a
        frame whose phase and per-edge jitter are varied.
     5. An ARP-reply-shaped exchange: an ARP request frame is the input; the
        "device" recognises it (broadcast/own-MAC dest, our target IP) and emits a
        correctly-framed ARP reply, which the independent decoder reads back and
        whose fields are asserted.

   FREQUENCY HONESTY (docs/frequency_and_timing.md, G8/A12): 10BASE-T has 50 ns
   Manchester half-bits. At the SHIPPED 50 MHz clock (1 tick = 20 ns) that is
   2.5 ticks -- SUB-TICK, it cannot be placed cleanly. 10BASE-T therefore genuinely
   NEEDS 100 MHz (5 ticks/half-bit); this is the clock the Ethernet track (C6)
   re-targets per A12. We model AT THAT ASSUMPTION: 1 tick = 10 ns (the 100 MHz
   grid), so a 50 ns half-bit = 5 ticks and a 100 ns bit = 10 ticks. We DO NOT
   claim 10BASE-T closes at the 50 MHz submission clock. *)

open Isa

let fails = ref 0
let checks = ref 0
let check name c =
  incr checks;
  Printf.printf "  [%s] %s\n" (if c then "PASS" else "FAIL") name;
  if not c then incr fails

(* ---- deterministic PRNG (xorshift), so random round-trips repeat ---- *)
let seed = ref 0x0BADF00D
let rand_bit () =
  let x = !seed in
  let x = x lxor (x lsl 13) in
  let x = x lxor (x lsr 7) in
  let x = x lxor (x lsl 17) in
  seed := x land 0x7FFF_FFFF;
  !seed land 1
let rand_bits n = List.init n (fun _ -> rand_bit ())
let rand_byte () = let b = ref 0 in for _ = 0 to 7 do b := (!b lsl 1) lor rand_bit () done; !b
let rand_in n = rand_byte () mod n   (* 0..n-1 *)

(* ---- list helpers ---- *)
let rec take n l = if n <= 0 then [] else match l with [] -> [] | x :: tl -> x :: take (n-1) tl
let rec drop n l = if n <= 0 then l else match l with [] -> [] | _ :: tl -> drop (n-1) tl

(* ---- timing model: the 100 MHz / 10 ns-tick assumption (see banner) ---- *)
let ns_per_tick = 10                 (* 100 MHz: one time-base tick = 10 ns *)
let half_ticks  = 5                  (* 50 ns Manchester half-bit = 5 ticks *)
let bit_ticks   = 2 * half_ticks     (* 100 ns bit = 10 ticks (10 Mbit/s)   *)
let td = 0                           (* the logical 10BASE-T transmit line pin *)

(* bytes are transmitted LSB-first on the wire (IEEE 802.3) *)
let bits_of_byte_lsb v = List.init 8 (fun i -> (v lsr i) land 1)
let byte_of_bits_lsb bits =
  fst (List.fold_left (fun (acc,k) b -> (acc lor (b lsl k), k+1)) (0,0) (take 8 bits))

(* =====================================================================
   1. Manchester (IEEE 802.3), as PURE functions on half-bit levels.
      0 -> [high; low]  (high->low mid transition)
      1 -> [low;  high] (low->high mid transition)
   ===================================================================== *)
let man_encode bits =
  List.concat_map (fun b -> if b = 1 then [0;1] else [1;0]) bits

let man_decode halves =             (* consume pairs; None on illegal (no mid transition) *)
  let rec go acc = function
    | a :: b :: rest ->
      (match a, b with
       | 1, 0 -> go (0 :: acc) rest
       | 0, 1 -> go (1 :: acc) rest
       | _ -> None)                 (* [0;0] / [1;1] = violation (used by SFD/idle, not data) *)
    | [] -> Some (List.rev acc)
    | [_] -> Some (List.rev acc)    (* trailing half-bit: ignore *)
  in go [] halves

(* =====================================================================
   2. CRC32 Ethernet FCS: reflected, poly 0xEDB88320, init/xorout 0xFFFFFFFF.
   ===================================================================== *)
let crc32 bytes =
  let crc = ref 0xFFFFFFFF in
  List.iter (fun b ->
    crc := !crc lxor (b land 0xFF);
    for _ = 0 to 7 do
      crc := if !crc land 1 = 1 then (!crc lsr 1) lxor 0xEDB88320 else !crc lsr 1
    done) bytes;
  (!crc lxor 0xFFFFFFFF) land 0xFFFFFFFF

(* running register WITHOUT the final xorout -- used for the receiver residue *)
let crc32_reg bytes =
  let crc = ref 0xFFFFFFFF in
  List.iter (fun b ->
    crc := !crc lxor (b land 0xFF);
    for _ = 0 to 7 do
      crc := if !crc land 1 = 1 then (!crc lsr 1) lxor 0xEDB88320 else !crc lsr 1
    done) bytes;
  !crc land 0xFFFFFFFF

let revbits32 x =
  let r = ref 0 in
  for i = 0 to 31 do if (x lsr i) land 1 = 1 then r := !r lor (1 lsl (31 - i)) done;
  !r

(* FCS as the 4 on-wire bytes (little-endian: the x^0..x^7 byte first) *)
let fcs_bytes fcs =
  [ fcs land 0xFF; (fcs lsr 8) land 0xFF; (fcs lsr 16) land 0xFF; (fcs lsr 24) land 0xFF ]

(* =====================================================================
   3. Framing. preamble(7x0x55)+SFD(0xD5)+dst+src+ethertype+payload(pad46)+FCS.
   ===================================================================== *)
let preamble = List.init 7 (fun _ -> 0x55)
let sfd = 0xD5
let min_payload = 46                 (* -> 60 bytes before FCS -> 64-byte min frame *)

(* the MAC/type/payload with min-frame pad, plus its FCS appended *)
let frame_bytes ~dst ~src ~etype ~payload =
  let payload =
    if List.length payload < min_payload
    then payload @ List.init (min_payload - List.length payload) (fun _ -> 0)
    else payload in
  let body = dst @ src @ [ (etype lsr 8) land 0xFF; etype land 0xFF ] @ payload in
  let fcs = crc32 body in
  body @ fcs_bytes fcs

(* full on-wire byte stream *)
let wire_bytes fb = preamble @ [ sfd ] @ fb

(* half-bit level stream for a byte list (LSB-first bytes, Manchester per bit) *)
let wire_halfbits bytes =
  List.concat_map (fun byte -> man_encode (bits_of_byte_lsb byte)) bytes

(* ---- emit a half-bit level schedule via the ISA, with optional phase & jitter ----
   Each half-bit level is driven by a SET; the schedule is expressed as absolute
   times so a per-edge jitter can be injected without accumulating drift. idle=Low. *)
let prog_of_halfbits ?(phase = 0) ?(jitter = fun _ -> 0) halfs =
  let halfs = Array.of_list halfs in
  let n = Array.length halfs in
  let at i = phase + i * half_ticks + jitter i in
  (* (abs_time, value) per half-bit; prepend an idle sample if the stream starts > 0 *)
  let sched = List.init n (fun i -> (at i, if halfs.(i) = 1 then High else Low)) in
  let sched = match sched with (t0,_) :: _ when t0 > 0 -> (0, Low) :: sched | _ -> sched in
  let rec build = function
    | (t,v) :: ((t2,_) :: _ as rest) -> set ~pin:td ~delay:(t2 - t) v :: build rest
    | [(_,v)] -> [ set ~pin:td ~delay:bit_ticks v ]     (* trailing hold then idle *)
    | [] -> [] in
  Array.of_list (build sched)

let prog_of_frame ?phase ?jitter fb = prog_of_halfbits ?phase ?jitter (wire_halfbits (wire_bytes fb))
let run_prog p = (Emu.run p).Emu.events

(* ---- independent receiver pieces ---- *)

(* edge list (time, now_high?) from level CHANGES on the line (ignores redundant SETs) *)
let edges events ~idle =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = td) events in
  let prev = ref idle and acc = ref [] in
  List.iter (fun (e : Emu.event) ->
    if Emu.is_high e.v <> Emu.is_high !prev then acc := (e.t, Emu.is_high e.v) :: !acc;
    prev := e.v) evs;
  List.rev !acc

(* recover the bit period T from the preamble: during 10101010 every edge is a
   mid-bit transition spaced exactly T apart, so the median of the first few
   inter-edge intervals is T -- no presupplied clock. *)
let recover_period edges =
  let ts = List.map fst (take 16 edges) in
  let rec diffs = function a :: (b :: _ as r) -> (b - a) :: diffs r | _ -> [] in
  let ivs = List.sort compare (diffs ts) in
  match ivs with [] -> bit_ticks | _ -> List.nth ivs (List.length ivs / 2)

(* decode the data bits by sampling the SECOND half-bit (bit = its level), using a
   clock (t0=first mid-bit transition, tperiod=bit period). Quarter-bit sample. *)
let decode_bits events ~t0 ~tperiod =
  let last = Emu.last_time events in
  let nbits = (last - t0) / tperiod + 2 in
  List.init (max 0 nbits) (fun k ->
    let s = t0 + k * tperiod + tperiod / 4 in
    if Emu.is_high (Emu.level_at events ~idle:Emu.L0 ~pin:td ~t:s) then 1 else 0)

(* fixed/known-clock sampling: bit0's mid transition is at T/2 *)
let decode_bits_fixed events = decode_bits events ~t0:half_ticks ~tperiod:bit_ticks

(* edge-timestamp clock recovery: period and phase recovered from edges only *)
let decode_bits_recovered events =
  match edges events ~idle:Emu.L0 with
  | [] -> []
  | (t0, _) :: _ as e -> decode_bits events ~t0 ~tperiod:(recover_period e)

(* preamble-lock: find the SFD (0xD5 = LSB-first 1,0,1,0,1,0,1,1) -- the first
   place the strict preamble alternation is broken by the trailing "1,1". Returns
   the bit index just AFTER the SFD, i.e. where the MAC header begins. *)
let sfd_pat = bits_of_byte_lsb 0xD5
let sfd_lock bits =
  let rec eq a b = match a, b with [] , _ -> true | x :: a', y :: b' -> x = y && eq a' b' | _ -> false in
  let rec go i bs = if eq sfd_pat bs then Some (i + 8)
    else match bs with [] -> None | _ :: tl -> go (i + 1) tl in
  go 0 bits

let bytes_of_bits bits =
  let n = List.length bits / 8 in
  List.init n (fun i -> byte_of_bits_lsb (drop (i * 8) bits))

type frame = { dst : int list; src : int list; etype : int; payload : int list; fcs_ok : bool }

let parse_frame fb =
  let a = Array.of_list fb in
  let n = Array.length a in
  let sub o l = Array.to_list (Array.sub a o l) in
  let dst = sub 0 6 and src = sub 6 6 in
  let etype = (a.(12) lsl 8) lor a.(13) in
  let body = sub 0 (n - 4) in
  let fcs_rx = a.(n-4) lor (a.(n-3) lsl 8) lor (a.(n-2) lsl 16) lor (a.(n-1) lsl 24) in
  { dst; src; etype; payload = sub 14 (n - 4 - 14); fcs_ok = (crc32 body = fcs_rx) }

(* the full independent receive path: waveform -> frame (or None).
   [recovered]=true uses the edge-timestamp clock recovery; else a known clock. *)
let receive ?(recovered = false) events =
  let bits = if recovered then decode_bits_recovered events else decode_bits_fixed events in
  match sfd_lock bits with
  | None -> None
  | Some p ->
    let fb = bytes_of_bits (drop p bits) in
    if List.length fb < 18 then None else Some (parse_frame fb)

(* =====================================================================
   The run.
   ===================================================================== *)
let () =
  Printf.printf "=== C6: 10BASE-T Ethernet as firmware on the one ISA (SIM; 100 MHz / 10 ns-tick model) ===\n";

  (* -- 1. Manchester pure round-trip -- *)
  check "Manchester 0 -> [hi;lo], 1 -> [lo;hi] (IEEE 802.3 convention)"
    (man_encode [0] = [1;0] && man_encode [1] = [0;1]);
  let man_rt = ref true in
  for _ = 1 to 1000 do
    let b = rand_bits (8 + rand_in 200) in
    match man_decode (man_encode b) with Some d -> if d <> b then man_rt := false | None -> man_rt := false
  done;
  check "Manchester encode/decode round-trip (1000 random bitstreams)" !man_rt;
  check "Manchester decode REJECTS a missing mid-bit transition ([0;0])"
    (man_decode [0;0] = None && man_decode [1;1] = None);

  (* -- 2. CRC32 Ethernet FCS -- *)
  let ascii_123456789 = List.init 9 (fun i -> Char.code '1' + i) in
  check "CRC32(\"123456789\") = 0xCBF43926 (published catalog vector)"
    (crc32 ascii_123456789 = 0xCBF43926);
  (* receiver residue: register (no xorout) over body++FCS is the fixed Ethernet residue *)
  let residue_ok = ref true in
  for _ = 1 to 1000 do
    let body = List.init (1 + rand_in 60) (fun _ -> rand_byte ()) in
    let full = body @ fcs_bytes (crc32 body) in
    if crc32_reg full <> 0xDEBB20E3 then residue_ok := false
  done;
  check "CRC32 receiver residue is the constant 0xDEBB20E3 over 1000 random frames" !residue_ok;
  check "...and its bit-reversal is the classic MSB-first Ethernet residue 0xC704DD7B"
    (revbits32 0xDEBB20E3 = 0xC704DD7B);
  let crc_detect = ref true in
  for _ = 1 to 1000 do
    let body = List.init (1 + rand_in 60) (fun _ -> rand_byte ()) in
    let bi = rand_in (List.length body) and bp = rand_in 8 in
    let bad = List.mapi (fun i b -> if i = bi then b lxor (1 lsl bp) else b) body in
    if crc32 body = crc32 bad then crc_detect := false
  done;
  check "CRC32 detects every single-bit error (1000 trials)" !crc_detect;

  (* -- 3. framing: emit via ISA, independent decoder preamble-locks + checks FCS -- *)
  let dst = [0x02;0x00;0x00;0x00;0x00;0x01] in
  let src = [0x02;0x00;0x00;0x00;0x00;0x02] in
  let frame_rt = ref true and pad_ok = ref true in
  List.iter (fun payload ->
    let fb = frame_bytes ~dst ~src ~etype:0x0800 ~payload in
    if List.length fb <> 64 then pad_ok := false;   (* min-frame pad to 64 incl FCS *)
    let ev = run_prog (prog_of_frame fb) in
    match receive ev with
    | Some f ->
      let want_pl = payload @ List.init (min_payload - List.length payload) (fun _ -> 0) in
      if not (f.dst = dst && f.src = src && f.etype = 0x0800 && f.payload = want_pl && f.fcs_ok)
      then frame_rt := false
    | None -> frame_rt := false)
    [ []; [0xDE;0xAD]; [0x11;0x22;0x33;0x44;0x55]; List.init 20 (fun i -> i * 11 land 0xFF) ];
  check "min-frame pad: short payloads padded to a 64-byte frame (incl 4-byte FCS)" !pad_ok;
  check "frame emit(Manchester on pin)->decode: preamble-lock, MAC/type/payload + FCS recovered" !frame_rt;

  (* a larger (already >= min) payload, no pad needed *)
  let big = List.init 100 (fun i -> (i * 37 + 5) land 0xFF) in
  let ev_big = run_prog (prog_of_frame (frame_bytes ~dst ~src ~etype:0x0806 ~payload:big)) in
  check "full-size payload (100 B) emit->decode round-trips with FCS"
    (match receive ev_big with Some f -> f.payload = big && f.fcs_ok && f.etype = 0x0806 | None -> false);

  (* corruption: flip one payload half-bit's wave by corrupting the frame byte -> FCS must fail *)
  let bad_fb =
    let fb = frame_bytes ~dst ~src ~etype:0x0800 ~payload:[0x12;0x34;0x56] in
    List.mapi (fun i b -> if i = 16 then b lxor 0x01 else b) fb in
  check "corrupted frame fails the FCS check (oracle rejects)"
    (match receive (run_prog (prog_of_frame bad_fb)) with Some f -> not f.fcs_ok | None -> true);

  (* link (idle) pulses: NLP = isolated ~100 ns high pulses on the idle line; the
     decoder finds NO SFD (not a frame), and the pulses are countable as edges. *)
  let nlp = Array.of_list
      (List.concat_map (fun _ ->
         [ set ~pin:td ~delay:bit_ticks High; set ~pin:td ~delay:(1600) Low ])
         (List.init 4 Fun.id)) in
  let nlp_ev = run_prog nlp in
  check "link (NLP idle) pulses are NOT decoded as a frame (no SFD lock)"
    (receive nlp_ev = None);
  check "link pulses are present as 4 isolated rising edges"
    (List.length (List.filter snd (edges nlp_ev ~idle:Emu.L0)) = 4);

  (* -- 4. RX clock recovery from edge timestamps (no presupplied clock/phase) -- *)
  let base_payload = [0xA5;0x5A;0xC3;0x3C;0xFF] in
  let base_want = base_payload @ List.init (min_payload - List.length base_payload) (fun _ -> 0) in
  let base_fb = frame_bytes ~dst ~src ~etype:0x0800 ~payload:base_payload in
  (* period is recovered as exactly the bit period from the preamble *)
  let ev0 = run_prog (prog_of_frame base_fb) in
  check "clock recovery: bit period recovered from preamble edges = 10 ticks (100 ns)"
    (recover_period (edges ev0 ~idle:Emu.L0) = bit_ticks);
  (* vary phase: start the whole frame at several offsets; recovery must still read it *)
  let phase_ok = ref true in
  List.iter (fun phase ->
    let ev = run_prog (prog_of_frame ~phase base_fb) in
    match receive ~recovered:true ev with
    | Some f -> if not (f.fcs_ok && f.payload = base_want && f.dst = dst && f.src = src) then phase_ok := false
    | None -> phase_ok := false)
    [ 0; 3; 7; 20; 100 ];
  check "clock recovery decodes the frame across phase offsets {0,3,7,20,100} ticks" !phase_ok;
  (* vary per-edge jitter: +/-1 tick (+/-10 ns) injected independently on each
     half-bit boundary (well inside the +/- quarter-bit (25 ns) sampling margin) *)
  let jitter_ok = ref true and jitter_fired = ref false in
  for _ = 1 to 50 do
    let jit = Array.init 4000 (fun _ -> rand_in 3 - 1) in       (* -1,0,+1 *)
    if Array.exists (fun j -> j <> 0) jit then jitter_fired := true;
    let ev = run_prog (prog_of_frame ~jitter:(fun i -> jit.(i)) base_fb) in
    match receive ~recovered:true ev with
    | Some f -> if not f.fcs_ok then jitter_ok := false
    | None -> jitter_ok := false
  done;
  check "clock recovery decodes the frame under +/-1 tick (+/-10 ns) per-edge jitter (50 trials)"
    (!jitter_ok && !jitter_fired);

  (* -- 5. ARP-reply-shaped exchange (as far as sim allows) -- *)
  let my_mac = [0x02;0xDE;0xAD;0xBE;0xEF;0x01] in
  let my_ip  = [192;168;0;10] in
  let peer_mac = [0x02;0x11;0x22;0x33;0x44;0x55] in
  let peer_ip  = [192;168;0;20] in
  let bcast = List.init 6 (fun _ -> 0xFF) in
  let arp_payload ~oper ~sha ~spa ~tha ~tpa =
    [ 0x00;0x01;  (* htype = Ethernet *)
      0x08;0x00;  (* ptype = IPv4 *)
      0x06;       (* hlen *)
      0x04;       (* plen *)
      0x00; oper ] (* oper: 1=request, 2=reply *)
    @ sha @ spa @ tha @ tpa in
  (* host (independent model) builds the ARP REQUEST "who has my_ip? tell peer" *)
  let request = frame_bytes ~dst:bcast ~src:peer_mac ~etype:0x0806
      ~payload:(arp_payload ~oper:1 ~sha:peer_mac ~spa:peer_ip ~tha:(List.init 6 (fun _ -> 0)) ~tpa:my_ip) in
  let req_ev = run_prog (prog_of_frame request) in
  (* the device decodes the request off the wire (independent decoder) *)
  let decoded_req = receive req_ev in
  check "ARP request emit->decode: broadcast dest, ethertype 0x0806, FCS ok"
    (match decoded_req with
     | Some f -> f.dst = bcast && f.etype = 0x0806 && f.fcs_ok
     | None -> false);
  (* device DECISION logic (would be a sequencer branch / tiny control core): is
     this ARP, addressed to us (broadcast or our MAC), a request for our IP? *)
  let should_reply =
    match decoded_req with
    | Some f when f.etype = 0x0806 && (f.dst = bcast || f.dst = my_mac) ->
      let p = Array.of_list f.payload in
      let oper = p.(7) and tpa = Array.to_list (Array.sub p 24 4) and sha = Array.to_list (Array.sub p 8 6) in
      oper = 1 && tpa = my_ip && sha = peer_mac
    | _ -> false in
  check "device recognises the ARP request addressed to it (broadcast + our target IP)" should_reply;
  (* negative: an ARP request for a DIFFERENT IP must not trigger a reply *)
  let other_req = frame_bytes ~dst:bcast ~src:peer_mac ~etype:0x0806
      ~payload:(arp_payload ~oper:1 ~sha:peer_mac ~spa:peer_ip ~tha:(List.init 6 (fun _ -> 0)) ~tpa:[192;168;0;99]) in
  let not_ours =
    match receive (run_prog (prog_of_frame other_req)) with
    | Some f -> let p = Array.of_list f.payload in Array.to_list (Array.sub p 24 4) <> my_ip
    | None -> false in
  check "ARP request for a foreign IP decodes but is NOT ours (no reply)" not_ours;
  (* device (firmware) emits the ARP REPLY only when it recognised the request *)
  let reply_payload = arp_payload ~oper:2 ~sha:my_mac ~spa:my_ip ~tha:peer_mac ~tpa:peer_ip in
  let reply_ev =
    if should_reply then
      run_prog (prog_of_frame (frame_bytes ~dst:peer_mac ~src:my_mac ~etype:0x0806 ~payload:reply_payload))
    else run_prog [||] in
  (* host decodes the reply off the wire and asserts the fields *)
  let reply_ok =
    match receive reply_ev with
    | Some f ->
      let p = Array.of_list f.payload in
      f.dst = peer_mac && f.src = my_mac && f.etype = 0x0806 && f.fcs_ok
      && p.(7) = 2                                    (* oper = reply *)
      && Array.to_list (Array.sub p 8 6)  = my_mac    (* sender hw = us *)
      && Array.to_list (Array.sub p 14 4) = my_ip     (* sender proto = our IP *)
      && Array.to_list (Array.sub p 18 6) = peer_mac  (* target hw = requester *)
      && Array.to_list (Array.sub p 24 4) = peer_ip   (* target proto = requester IP *)
    | None -> false in
  check "device emits a correctly-framed ARP REPLY; host decodes it; all fields assert" reply_ok;

  (* -- frequency frontier (G8/A12): assert the honest clock story -- *)
  check "half-bit is SUB-TICK at 50 MHz: 50 ns / 20 ns = 2.5 ticks (non-integer, cannot place)"
    (50 mod 20 <> 0 && 50 / 20 = 2);
  check "at the C6/A12 100 MHz target (this model): 50 ns half-bit = 5 ticks exactly"
    (half_ticks = 5 && ns_per_tick = 10 && half_ticks * ns_per_tick = 50
     && bit_ticks * ns_per_tick = 100);

  Printf.printf "\n--- honesty / scope ---\n";
  Printf.printf
    "SIM-ONLY, and at a HIGHER CLOCK than the shipped part. This exercises the\n\
    \  EMULATOR (lib/emu Emu.run) over the one ISA -- NOT the hardened RTL\n\
    \  (src/pe_soc.v is untouched). 10BASE-T's 50 ns Manchester half-bit is 2.5\n\
    \  ticks at the 50 MHz submission clock (SUB-TICK, cannot be placed) and so\n\
    \  genuinely NEEDS 100 MHz per A12/G8; everything here is modelled on that\n\
    \  100 MHz grid (1 tick = 10 ns, 5 ticks/half-bit). We do NOT claim 10BASE-T\n\
    \  closes at 50 MHz. What IS proven in sim: the chip's role as WAVEFORM\n\
    \  GENERATION -- firmware Manchester-encodes a preamble/SFD/MAC/type/payload\n\
    \  (min-frame padded) /FCS Ethernet frame onto a line pin (SET per half-bit),\n\
    \  and an INDEPENDENT decoder preamble-locks, Manchester-decodes, checks the\n\
    \  CRC32 FCS and extracts the fields; a SECOND decoder recovers the bit clock\n\
    \  from edge timestamps alone (no supplied clock), tolerant to the phase and\n\
    \  +/-10 ns jitter tested; and an ARP request/reply exchange is modelled (the\n\
    \  addr-match/reply DECISION is OCaml -- a sequencer branch or tiny control\n\
    \  core on silicon -- while the on-wire framing is real firmware output).\n\
    \  NOT proven here: the real differential PHY (TD+/TD- + magnetics/transformer),\n\
    \  link-pulse/auto-neg electrical behaviour, 100 MHz timing closure (re-closing\n\
    \  the PIFO min-select tree, G5/G6), and a real Linux ping -- those are H4\n\
    \  (real SoC/ping) and H5 (Pmod/magnetics), separate items.\n";

  Printf.printf "\n=== %d checks, %d failed ===\n" !checks !fails;
  if !fails = 0 then
    Printf.printf "C6 10BASE-T: Manchester, CRC32 (vector+residue), preamble/SFD framing with \
                   min-frame pad, edge-timestamp clock recovery, and an ARP request/reply \
                   exchange all round-trip in sim (100 MHz model).\n"
  else (Printf.eprintf "eth_10baset: %d FAILED\n" !fails; exit 1)
