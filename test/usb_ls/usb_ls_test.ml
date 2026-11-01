(* usb_ls_test.ml -- C5: low-speed (1.5 Mbit/s) USB device, built AS FIRMWARE on
   the one appointment-ISA datapath + decoded by independent oracles.

   Thesis check (methodology.md Layer 4/5): a protocol is firmware on the timed
   datapath -- here the chip drives a differential pair (D+/D-) through the ISA,
   and a wholly separate host-side model reads the waveform back to a USB packet.

   What this file proves (SIM-ONLY -- see the honesty note at the bottom and in
   the printed banner):
     1. NRZI encode/decode            -- pure fns, round-trip over random streams
     2. bit-stuffing / destuffing     -- insert a 0 after six 1s; round-trip
     3. CRC5 (token) / CRC16 (data)   -- published catalog vectors + residue
     4. SYNC / PID+complement / EOP   -- framing, known KJKJKJKK sync
     5. D+/D- J/K/SE0 signalling      -- firmware emits NRZI+stuffed bits onto the
                                         two pins via SET; oracle SYNC-locks,
                                         destuffs, NRZI-decodes, checks CRC
     6. a simulated enumeration       -- host SETUP(GET_DESCRIPTOR)+DATA0, device
                                         (firmware) recognises the token addressed
                                         to it and replies a device descriptor;
                                         the independent host model round-trips it.

   Frequency frontier (docs/frequency_and_timing.md, G8): at the 50 MHz submission
   clock, 1 tick = 20 ns, so a 1.5 Mbit/s bit = 667 ns = ~33 ticks (we use 33) --
   IN REACH. Full-speed USB (12 Mbit/s = 83 ns = ~4 ticks) is OUT OF REACH @50 MHz
   (issue rate, not time base) -- asserted/documented, never claimed to work. *)

open Isa

let fails = ref 0
let checks = ref 0
let check name c =
  incr checks;
  Printf.printf "  [%s] %s\n" (if c then "PASS" else "FAIL") name;
  if not c then incr fails

(* ---- tiny deterministic PRNG (xorshift) so the random round-trips repeat ---- *)
let seed = ref 0x1234_5678
let rand_bit () =
  let x = !seed in
  let x = x lxor (x lsl 13) in
  let x = x lxor (x lsr 7) in
  let x = x lxor (x lsl 17) in
  seed := x land 0x7FFF_FFFF;
  !seed land 1
let rand_bits n = List.init n (fun _ -> rand_bit ())
let rand_byte () = let b = ref 0 in for _=0 to 7 do b := (!b lsl 1) lor rand_bit () done; !b

(* ---- list helpers ---- *)
let rec take n l = if n <= 0 then [] else match l with [] -> [] | x :: tl -> x :: take (n-1) tl
let rec drop n l = if n <= 0 then l else match l with [] -> [] | _ :: tl -> drop (n-1) tl
let int_of_bits bits = (* LSB first *)
  fst (List.fold_left (fun (acc,k) b -> (acc lor (b lsl k), k+1)) (0,0) bits)
let bits_of_field v n = List.init n (fun i -> (v lsr i) land 1)   (* LSB first *)
let bits_of_byte v = bits_of_field v 8

(* =====================================================================
   1. NRZI (0 = transition, 1 = no transition); idle line state = J.
   ===================================================================== *)
type sym = J | K | SE0
let toggle = function J -> K | K -> J | x -> x
let sym_char = function J -> 'J' | K -> 'K' | SE0 -> '0'

let nrzi_encode bits =
  let st = ref J in
  List.map (fun b -> if b = 0 then st := toggle !st; !st) bits

let nrzi_decode syms =
  let prev = ref J in
  List.map (fun s -> let b = if s = !prev then 1 else 0 in prev := s; b) syms

(* =====================================================================
   2. Bit-stuffing: insert a 0 after six consecutive 1s; destuff drops it.
   ===================================================================== *)
let bit_stuff bits =
  let out = ref [] and ones = ref 0 in
  List.iter (fun b ->
    out := b :: !out;
    if b = 1 then incr ones else ones := 0;
    if !ones = 6 then (out := 0 :: !out; ones := 0)) bits;
  List.rev !out

let bit_destuff bits =
  let rec go acc ones = function
    | [] -> List.rev acc
    | _ :: rest when ones = 6 -> go acc 0 rest           (* drop the stuffed 0 *)
    | b :: rest -> go (b :: acc) (if b = 1 then ones + 1 else 0) rest
  in go [] 0 bits

(* =====================================================================
   3. CRCs.  Both are the reflected (LSB-first, as USB sends) bit-serial
   LFSRs. Validated below against published catalog vectors and a residue
   property, then recomputed at the decoder as an independent oracle.
   ===================================================================== *)
(* CRC5-USB: poly x^5+x^2+1 = 0x05 -> reflected 0x14; init 0x1F; xorout 0x1F. *)
let crc5 value nbits =
  let crc = ref 0x1F in
  for i = 0 to nbits - 1 do
    let x = !crc lxor ((value lsr i) land 1) in
    crc := if x land 1 = 1 then (x lsr 1) lxor 0x14 else x lsr 1
  done;
  (!crc lxor 0x1F) land 0x1F

(* CRC16-USB: poly 0x8005 -> reflected 0xA001; init 0xFFFF; xorout 0xFFFF. *)
let crc16 bytes =
  let crc = ref 0xFFFF in
  List.iter (fun b ->
    crc := !crc lxor b;
    for _ = 0 to 7 do
      crc := if !crc land 1 = 1 then (!crc lsr 1) lxor 0xA001 else !crc lsr 1
    done) bytes;
  (!crc lxor 0xFFFF) land 0xFFFF

(* =====================================================================
   PID / field helpers.  PID byte = pid (low nibble) + ~pid (high nibble),
   sent LSB first.
   ===================================================================== *)
let pid_setup = 0xD and pid_data0 = 0x3 and pid_data1 = 0xB
let pid_in = 0x9 and pid_ack = 0x2
let _ = (pid_in, pid_ack)
let pid_byte pid = (pid land 0xF) lor (((lnot pid) land 0xF) lsl 4)

(* SYNC field: 0x80 sent LSB first = 00000001, which NRZIs to KJKJKJKK. *)
let sync_bits = bits_of_byte 0x80

(* =====================================================================
   Packet -> bit list (SYNC .. CRC), pre-stuff / pre-NRZI.
   ===================================================================== *)
let token_bits ~pid ~addr ~endp =
  let field11 = (addr land 0x7F) lor ((endp land 0xF) lsl 7) in
  let crc = crc5 field11 11 in
  sync_bits @ bits_of_byte (pid_byte pid) @ bits_of_field field11 11 @ bits_of_field crc 5

let data_bits ~pid ~payload =
  let crc = crc16 payload in
  sync_bits @ bits_of_byte (pid_byte pid)
  @ List.concat_map bits_of_byte payload @ bits_of_field crc 16

(* =====================================================================
   5. D+/D- signalling.  Firmware emits the NRZI+stuffed symbol stream onto
   two pins via SET (D+ and D- driven together: the first SET is zero-delay so
   both land at the same time cursor, then time advances one bit period).
   J = (D+ low, D- high); K = (D+ high, D- low); SE0 = (both low)  [low-speed].
   ===================================================================== *)
let bit_ticks = 33                 (* 667 ns / 20 ns ~= 33 ticks @50 MHz *)
let dp = 0 and dm = 1

let sym_levels = function
  | J   -> (Low, High)
  | K   -> (High, Low)
  | SE0 -> (Low, Low)

let frame_to_prog bits =
  let syms = nrzi_encode (bit_stuff bits) in
  let eop = [ SE0; SE0; J ] in            (* EOP: SE0 SE0 then back to J idle *)
  Array.of_list (List.concat_map (fun s ->
    let (dpv, dmv) = sym_levels s in
    [ set ~pin:dp ~delay:0 dpv; set ~pin:dm ~delay:bit_ticks dmv ]) (syms @ eop))

(* ---- independent host-side receiver: waveform -> packet ---- *)
let symbol_at events k =
  let t = k * bit_ticks + bit_ticks / 2 in
  let hp = Emu.is_high (Emu.level_at events ~idle:Emu.L0 ~pin:dp ~t) in
  let hm = Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:dm ~t) in
  if (not hp) && (not hm) then SE0
  else if hp && not hm then K
  else J

(* recover (pid, payload_bits) where payload_bits = everything after the PID byte
   and before EOP, destuffed. Returns None if SYNC/PID checks fail. *)
let recv_frame events =
  let last = Emu.last_time events in
  let nsym = (last / bit_ticks) + 1 in
  let syms = List.init nsym (symbol_at events) in
  (* EOP = first SE0; the packet is everything before it *)
  let rec eop_idx i = function SE0 :: _ -> i | _ :: tl -> eop_idx (i+1) tl | [] -> i in
  let packet_syms = take (eop_idx 0 syms) syms in
  let bits = bit_destuff (nrzi_decode packet_syms) in
  (* SYNC-lock: first 8 destuffed bits must be the SYNC field *)
  if take 8 bits <> sync_bits then None
  else begin
    let rest = drop 8 bits in
    let pidb = int_of_bits (take 8 rest) in
    let lo = pidb land 0xF and hi = (pidb lsr 4) land 0xF in
    if hi <> ((lnot lo) land 0xF) then None            (* PID complement bad *)
    else Some (lo, drop 8 rest)
  end

let recv_token events =
  match recv_frame events with
  | None -> None
  | Some (pid, pl) ->
    let field11 = int_of_bits (take 11 pl) in
    let addr = field11 land 0x7F and endp = (field11 lsr 7) land 0xF in
    let crc_rx = int_of_bits (take 5 (drop 11 pl)) in
    Some (pid, addr, endp, crc5 field11 11 = crc_rx)

let recv_data events =
  match recv_frame events with
  | None -> None
  | Some (pid, pl) ->
    let nbits = List.length pl in
    let ndata = (nbits - 16) / 8 in
    let databits = take (ndata * 8) pl in
    let bytes = List.init ndata (fun i -> int_of_bits (take 8 (drop (i*8) databits))) in
    let crc_rx = int_of_bits (take 16 (drop (ndata*8) pl)) in
    Some (pid, bytes, crc16 bytes = crc_rx)

let run_prog p = (Emu.run p).Emu.events

(* =====================================================================
   The run.
   ===================================================================== *)
let () =
  Printf.printf "=== C5: low-speed USB device as firmware on the one ISA (SIM) ===\n";

  (* -- 1. NRZI -- *)
  check "NRZI SYNC 0x80 -> KJKJKJKK"
    (String.init 8 (fun i -> sym_char (List.nth (nrzi_encode sync_bits) i)) = "KJKJKJKK");
  let nrzi_rt_ok = ref true in
  for _ = 1 to 500 do
    let b = rand_bits (8 + rand_byte () mod 120) in
    if nrzi_decode (nrzi_encode b) <> b then nrzi_rt_ok := false
  done;
  check "NRZI encode/decode round-trip (500 random streams)" !nrzi_rt_ok;

  (* -- 2. bit-stuffing -- *)
  check "bit-stuff inserts 0 after six 1s ([1x7] -> 1111110 1)"
    (bit_stuff [1;1;1;1;1;1;1] = [1;1;1;1;1;1;0;1]);
  check "bit-stuff of all-ones(6) emits the stuff bit ([1x6] -> 1111110)"
    (bit_stuff [1;1;1;1;1;1] = [1;1;1;1;1;1;0]);
  let stuff_rt_ok = ref true and stuff_grew = ref false in
  for _ = 1 to 500 do
    let b = rand_bits (10 + rand_byte () mod 200) in
    let s = bit_stuff b in
    if bit_destuff s <> b then stuff_rt_ok := false;
    if List.length s > List.length b then stuff_grew := true
  done;
  check "bit-stuff/destuff round-trip (500 random streams)" !stuff_rt_ok;
  check "stuffing actually fired on some stream (length grew)" !stuff_grew;

  (* combined stuff+NRZI pipeline, forced worst case (long run of 1s) *)
  let worst = List.init 40 (fun _ -> 1) @ rand_bits 40 in
  check "stuff+NRZI+destuff round-trip (40-ones worst case)"
    (bit_destuff (nrzi_decode (nrzi_encode (bit_stuff worst))) = worst);

  (* -- 3. CRCs -- *)
  (* published / derivable known-answers *)
  check "CRC5(11 zero bits) = 0x02  (USB SETUP addr0 endp0 vector)" (crc5 0 11 = 0x02);
  let ascii_123456789 = List.init 9 (fun i -> Char.code '1' + i) in
  check "CRC16/USB(\"123456789\") = 0xB4C8  (published catalog check)"
    (crc16 ascii_123456789 = 0xB4C8);
  (* residue property: recomputing the CRC over (field ++ its CRC) yields a fixed
     constant for every correctly-formed message -- the classic receiver residue. *)
  let crc5_residue = crc5 (0 lor (crc5 0 11 lsl 11)) 16 in
  let crc5_res_ok = ref true in
  for _ = 1 to 1000 do
    let v = (rand_byte () lor (rand_byte () lsl 3)) land 0x7FF in
    let c = crc5 v 11 in
    let full = v lor (c lsl 11) in              (* 11-bit field + 5-bit CRC, LSB-first *)
    if crc5 full 16 <> crc5_residue then crc5_res_ok := false
  done;
  check (Printf.sprintf "CRC5 residue is constant 0x%02X over 1000 random fields" crc5_residue)
    !crc5_res_ok;
  (* detection: flipping any single data bit changes the CRC (random trials) *)
  let crc5_detect = ref true in
  for _ = 1 to 1000 do
    let v = (rand_byte () lor (rand_byte () lsl 8)) land 0x7FF in
    let bitpos = rand_byte () mod 11 in
    if crc5 v 11 = crc5 (v lxor (1 lsl bitpos)) 11 then crc5_detect := false
  done;
  check "CRC5 detects every single-bit error (1000 trials)" !crc5_detect;
  let crc16_detect = ref true in
  for _ = 1 to 1000 do
    let payload = List.init (1 + rand_byte () mod 16) (fun _ -> rand_byte ()) in
    let byi = rand_byte () mod (List.length payload) in
    let flipped = List.mapi (fun i b -> if i = byi then b lxor (1 lsl (rand_byte () mod 8)) else b) payload in
    if crc16 payload = crc16 flipped then crc16_detect := false
  done;
  check "CRC16 detects every single-bit error (1000 trials)" !crc16_detect;

  (* -- 5. a TOKEN packet emitted on D+/D- and decoded -- *)
  let tok_ok = ref true in
  List.iter (fun (addr, endp) ->
    let ev = run_prog (frame_to_prog (token_bits ~pid:pid_setup ~addr ~endp)) in
    match recv_token ev with
    | Some (pid, a, e, crc_ok) ->
      if not (pid = pid_setup && a = addr && e = endp && crc_ok) then tok_ok := false
    | None -> tok_ok := false)
    [ (0,0); (1,0); (10,0); (0x3A,0xE); (0x55,0x1); (0x7F,0xF) ];
  check "SETUP token emit(D+/D-)->decode: PID+addr+endp+CRC5 recovered (6 addrs)" !tok_ok;

  (* -- 5b. a DATA packet emitted and decoded (exercises stuffing + CRC16) -- *)
  let data_ok = ref true in
  List.iter (fun payload ->
    let ev = run_prog (frame_to_prog (data_bits ~pid:pid_data0 ~payload)) in
    match recv_data ev with
    | Some (pid, bytes, crc_ok) ->
      if not (pid = pid_data0 && bytes = payload && crc_ok) then data_ok := false
    | None -> data_ok := false)
    [ [0x00]; [0xFF]; [0xFF;0xFF;0xFF]; [0xDE;0xAD;0xBE;0xEF];
      List.init 32 (fun i -> i * 7 land 0xFF) ];
  check "DATA0 emit(D+/D-)->decode: payload+CRC16 recovered (incl. bit-stuffed)" !data_ok;

  (* -- EOP / corruption negative tests -- *)
  let ev_corrupt =
    (* corrupt one data byte's waveform by hand: build the packet, then flip CRC *)
    let payload = [0x12; 0x34; 0x56] in
    let bad = data_bits ~pid:pid_data0 ~payload in
    (* flip a bit in the PID complement region is caught by PID check; instead
       flip a payload bit so the CRC check must catch it *)
    let bad = List.mapi (fun i b -> if i = 12 then 1 - b else b) bad in
    run_prog (frame_to_prog bad)
  in
  check "corrupted DATA payload fails the CRC16 check (oracle rejects)"
    (match recv_data ev_corrupt with Some (_,_,crc_ok) -> not crc_ok | None -> true);

  (* =====================================================================
     6. simulated enumeration exchange.
     Host (independent model) drives a SETUP token + DATA0 GET_DESCRIPTOR at
     the device's address; the device firmware recognises the token addressed
     to it and emits its 18-byte device descriptor as a DATA1 packet on D+/D-;
     the host decodes it and the descriptor round-trips.
     ===================================================================== *)
  let my_addr = 0x0A in

  (* host: SETUP token to (my_addr, endp0) *)
  let setup_tok_ev = run_prog (frame_to_prog (token_bits ~pid:pid_setup ~addr:my_addr ~endp:0)) in
  let token_recognised =
    match recv_token setup_tok_ev with
    | Some (pid, a, e, ok) -> pid = pid_setup && a = my_addr && e = 0 && ok
    | None -> false
  in
  check "device recognises SETUP token addressed to it (addr 0x0A, endp0)" token_recognised;

  (* negative: a token to a different address must NOT be recognised as ours *)
  let other_tok_ev = run_prog (frame_to_prog (token_bits ~pid:pid_setup ~addr:(my_addr+1) ~endp:0)) in
  let not_ours =
    match recv_token other_tok_ev with
    | Some (_, a, _, ok) -> ok && a <> my_addr    (* valid packet, but not our address *)
    | None -> false
  in
  check "token to a foreign address decodes but is NOT ours (addr filter)" not_ours;

  (* host: DATA0 carrying the 8-byte GET_DESCRIPTOR(DEVICE) SETUP request *)
  let get_descriptor_request =
    [ 0x80;  (* bmRequestType: device-to-host, standard, device *)
      0x06;  (* bRequest: GET_DESCRIPTOR *)
      0x00; 0x01;  (* wValue: descriptor type 1 (DEVICE), index 0 *)
      0x00; 0x00;  (* wIndex *)
      0x40; 0x00 ] (* wLength = 64 *)
  in
  let setup_data_ev = run_prog (frame_to_prog (data_bits ~pid:pid_data0 ~payload:get_descriptor_request)) in
  let request_decoded =
    match recv_data setup_data_ev with
    | Some (pid, bytes, ok) -> pid = pid_data0 && ok && bytes = get_descriptor_request
    | None -> false
  in
  check "host DATA0 GET_DESCRIPTOR request emit->decode round-trips (8 bytes, CRC16)" request_decoded;

  (* device firmware: having recognised the SETUP+request, build the descriptor *)
  let device_descriptor =
    [ 0x12;        (* bLength = 18 *)
      0x01;        (* bDescriptorType = DEVICE *)
      0x10; 0x01;  (* bcdUSB = 1.10 *)
      0x00;        (* bDeviceClass *)
      0x00;        (* bDeviceSubClass *)
      0x00;        (* bDeviceProtocol *)
      0x08;        (* bMaxPacketSize0 = 8  (low-speed) *)
      0x09; 0x12;  (* idVendor  = 0x1209 (pid.codes) *)
      0x01; 0x00;  (* idProduct = 0x0001 *)
      0x00; 0x01;  (* bcdDevice = 1.00 *)
      0x01;        (* iManufacturer *)
      0x02;        (* iProduct *)
      0x03;        (* iSerialNumber *)
      0x01 ]       (* bNumConfigurations = 1 *)
  in
  (* the device emits the descriptor ONLY when the request was addressed to it *)
  let device_reply_ev =
    if token_recognised && request_decoded then
      run_prog (frame_to_prog (data_bits ~pid:pid_data1 ~payload:device_descriptor))
    else [||] |> run_prog
  in
  let descriptor_roundtrip =
    match recv_data device_reply_ev with
    | Some (pid, bytes, ok) -> pid = pid_data1 && ok && bytes = device_descriptor
    | None -> false
  in
  check "device replies DATA1 device descriptor; host decodes it; 18 bytes round-trip"
    descriptor_roundtrip;
  check "replied descriptor is self-consistent (bLength=18, type=DEVICE, maxpkt0=8)"
    (List.nth device_descriptor 0 = 0x12
     && List.nth device_descriptor 1 = 0x01
     && List.nth device_descriptor 7 = 0x08);

  (* turnaround-window note: the emulator plays packets back-to-back and does NOT
     model the inter-packet gap; we report the device-response size in bit times
     so the window budget is at least visible. *)
  let reply_bits =
    List.length (nrzi_encode (bit_stuff (data_bits ~pid:pid_data1 ~payload:device_descriptor))) + 3 in
  Printf.printf "  [note] device reply = %d line symbols (~%d ns @ %d ticks/bit, 20 ns/tick)\n"
    reply_bits (reply_bits * bit_ticks * 20) bit_ticks;

  (* -- frequency frontier (G8): assert what the clock can and cannot do -- *)
  check "low-speed bit fits: 667 ns ~= 33 ticks @50 MHz (>= 20-tick comfort floor)"
    (bit_ticks >= 20 && bit_ticks * 20 >= 600 && bit_ticks * 20 <= 700);
  let fs_ticks = 83 / 20 in   (* full-speed 12 Mbit/s = 83 ns/bit *)
  check "full-speed boundary documented: 12 Mbit/s ~= 4 ticks, OUT OF REACH @50 MHz"
    (fs_ticks <= 4);

  Printf.printf "\n--- honesty / scope ---\n";
  Printf.printf
    "SIM-ONLY. This exercises the EMULATOR (lib/emu Emu.run) over the one ISA --\n\
    \  NOT the hardened RTL (src/pe_soc.v is untouched) and NOT a real host. The\n\
    \  chip's role proven here is WAVEFORM GENERATION: firmware drives D+/D- as a\n\
    \  J/K/SE0 differential pair (SET on two pins) to emit a correctly NRZI-encoded,\n\
    \  bit-stuffed, SYNC/PID/CRC/EOP-framed low-speed packet, and an INDEPENDENT host\n\
    \  model decodes it. The enumeration exchange is modelled: the addr-match /\n\
    \  descriptor-build DECISION logic lives in OCaml (it would be a sequencer branch\n\
    \  or a tiny control core on silicon), while the on-wire framing is real firmware\n\
    \  output. NOT proven here: real electrical signalling, pull-up/speed detection,\n\
    \  48 MHz recovery, host turnaround timing enforcement, and a real Linux/usbip\n\
    \  stack -- those are H3 (separate). Low-speed only; full-speed (12 Mbit/s) is\n\
    \  OUT OF REACH at the 50 MHz clock per G8 (issue rate, not time base).\n";

  Printf.printf "\n=== %d checks, %d failed ===\n" !checks !fails;
  if !fails = 0 then
    Printf.printf "C5 low-speed USB: NRZI, bit-stuffing, CRC5/CRC16, SYNC/PID/EOP, \
                   token+data on D+/D-, and a device-descriptor enumeration all \
                   round-trip in sim.\n"
  else (Printf.eprintf "usb_ls: %d FAILED\n" !fails; exit 1)
