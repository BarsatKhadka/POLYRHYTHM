(* gen.ml -- low-speed USB on the REAL hardened SoC RTL (push from sim to silicon).

   test/usb_ls proves NRZI / bit-stuffing / CRC5 / CRC16 / SYNC-PID-EOP and a
   GET_DESCRIPTOR enumeration at the EMULATOR / firmware-oracle level. This
   generator pushes the SAME low-speed USB device onto the ACTUAL submission SoC
   RTL (src/pe_soc.v + sequencer + PIFO), driven by a HOST MODEL ON THE PINS:

     ONE firmware runs on the real chip and drives the low-speed D+/D- pair --
     uo_out[0] = D+, uo_out[1] = D- (complement) -- NRZI-encoding the packet onto
     the differential line at the bit-period grid. rtl/pe_soc_usb_tb.v is the host:
     it reads uo_out[0]/[1] at each bit centre (exactly as a USB host reads the
     line), checks the pair is a valid J/K (D- = ~D+), recovers the D+ level
     stream and asserts recovered == EXP. An INDEPENDENT host model (this file, at
     model level) then decodes those recovered bits back to a USB packet and
     checks the CRC and the recovered payload. Reading the line directly (rather
     than the chip's 16-deep A3/A4 RX FIFO) is what lets a full 96-symbol 8-byte
     packet round-trip on the real chip.

   Two firmwares, together an enumeration round-trip on the real RTL:
     1. setup_token   -- a SETUP token to device address 0x0A, endpoint 0
                         (recovered bits -> PID + addr + endp + CRC5, host-decoded)
     2. desc8_reply   -- the device's DATA1 reply to the first GET_DESCRIPTOR: the
                         first bMaxPacketSize0 = 8 bytes of the DEVICE descriptor
                         (recovered bits -> PID + 8 bytes + CRC16, host-decoded).
                         (The full 18-byte descriptor is 179 NRZI symbols; at 4
                         prog words / sampled symbol that is > the 512-word SRAM
                         program memory, so the on-RTL packet is the spec-correct
                         FIRST low-speed transaction of exactly 8 bytes. The full
                         18-byte round-trip stays proven at model level in usb_ls.)

   HONEST host/chip split (the ISA has no arithmetic -- the chip is a TIMING
   engine, not a CPU): CRC5, CRC16, bit-stuffing and NRZI symbol assignment are
   HOST-computed and baked into the emitted level sequence. The REAL RTL does the
   NRZI LINE TIMING: it drives the J/K differential transitions on uo_out[0]/[1]
   at the bit-period grid, from appointments fired by the sequencer + PIFO through
   the chip's output registers. The host model (the testbench) reads the pins and
   decodes; addr-match / descriptor-build DECISION logic is host-side. Full-speed
   USB (12 Mbit/s ~= 4 ticks @50 MHz) is OUT OF REACH per G8 and never claimed.

   Bit period P = 33 ticks = 660 ns ~= the 667 ns low-speed (1.5 Mbit/s) bit at
   the 50 MHz submission clock (20 ns/tick). On the pins: K -> (D+ high, D- low),
   J -> (D+ low, D- high); the host reads the D+ stream (1=K, 0=J) and checks
   D- = ~D+. EOP (SE0 SE0 J) is framing and is NOT in the read window; the host
   model knows the frame length. *)

open Isa

(* ===================== USB pure functions (copied from test/usb_ls, same
   discipline as test/certmodel copying schedcert: a standalone oracle) ======= *)

let rec take n l = if n <= 0 then [] else match l with [] -> [] | x :: tl -> x :: take (n-1) tl
let rec drop n l = if n <= 0 then l else match l with [] -> [] | _ :: tl -> drop (n-1) tl
let int_of_bits bits = fst (List.fold_left (fun (acc,k) b -> (acc lor (b lsl k), k+1)) (0,0) bits)
let bits_of_field v n = List.init n (fun i -> (v lsr i) land 1)   (* LSB first *)
let bits_of_byte v = bits_of_field v 8

type sym = J | K | SE0
let _ = SE0   (* EOP (SE0) is framing, not part of the sampled window *)
let toggle = function J -> K | K -> J | x -> x

let nrzi_encode bits =
  let st = ref J in
  List.map (fun b -> if b = 0 then st := toggle !st; !st) bits

let nrzi_decode syms =
  let prev = ref J in
  List.map (fun s -> let b = if s = !prev then 1 else 0 in prev := s; b) syms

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
    | _ :: rest when ones = 6 -> go acc 0 rest
    | b :: rest -> go (b :: acc) (if b = 1 then ones + 1 else 0) rest
  in go [] 0 bits

(* CRC5-USB: poly 0x05 -> reflected 0x14; init 0x1F; xorout 0x1F. *)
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

let pid_setup = 0xD and pid_data1 = 0xB
let pid_byte pid = (pid land 0xF) lor (((lnot pid) land 0xF) lsl 4)
let sync_bits = bits_of_byte 0x80   (* NRZIs to KJKJKJKK *)

let token_bits ~pid ~addr ~endp =
  let field11 = (addr land 0x7F) lor ((endp land 0xF) lsl 7) in
  let crc = crc5 field11 11 in
  sync_bits @ bits_of_byte (pid_byte pid) @ bits_of_field field11 11 @ bits_of_field crc 5

let data_bits ~pid ~payload =
  let crc = crc16 payload in
  sync_bits @ bits_of_byte (pid_byte pid)
  @ List.concat_map bits_of_byte payload @ bits_of_field crc 16

(* packet bits (SYNC..CRC, pre-stuff/pre-NRZI) -> NRZI symbol stream (NO EOP: the
   EOP is framing, not sampled). Returns the symbol list. *)
let frame_syms bits = nrzi_encode (bit_stuff bits)

(* ===================== host-side decode of a recovered D+ level stream ====== *)
(* recovered levels are single-ended D+ : 1 = K, 0 = J. Decode -> (pid, payload
   bits after the PID byte), or None if SYNC / PID-complement checks fail. *)
let decode_levels levels =
  let syms = List.map (fun b -> if b = 1 then K else J) levels in
  let bits = bit_destuff (nrzi_decode syms) in
  if take 8 bits <> sync_bits then None
  else
    let rest = drop 8 bits in
    let pidb = int_of_bits (take 8 rest) in
    let lo = pidb land 0xF and hi = (pidb lsr 4) land 0xF in
    if hi <> ((lnot lo) land 0xF) then None
    else Some (lo, drop 8 rest)

let decode_token levels =
  match decode_levels levels with
  | None -> None
  | Some (pid, pl) ->
    let field11 = int_of_bits (take 11 pl) in
    let addr = field11 land 0x7F and endp = (field11 lsr 7) land 0xF in
    let crc_rx = int_of_bits (take 5 (drop 11 pl)) in
    Some (pid, addr, endp, crc5 field11 11 = crc_rx)

let decode_data levels ndata =
  match decode_levels levels with
  | None -> None
  | Some (pid, pl) ->
    let databits = take (ndata * 8) pl in
    let bytes = List.init ndata (fun i -> int_of_bits (take 8 (drop (i*8) databits))) in
    let crc_rx = int_of_bits (take 16 (drop (ndata*8) pl)) in
    Some (pid, bytes, crc16 bytes = crc_rx)

(* ===================== firmware: drive the D+/D- differential pair ==========
   Per NRZI symbol the firmware drives BOTH pins of a low-speed differential pair
   at the bit-period grid: D+ (uo_out[0]) = K?high:low, D- (uo_out[1]) = its
   complement. The testbench is a HOST MODEL ON THE PINS: it reads uo_out[0]/[1]
   at each bit centre, checks the pair is a valid J/K (D- = ~D+) and recovers the
   D+ level stream -- exactly how a USB host reads the line (no RX-FIFO limit, so
   a full 8-byte / 96-symbol packet works on the real chip). *)
let p = 33                 (* 660 ns ~= 667 ns low-speed bit @50 MHz *)
let dp_pin = 0             (* uo_out[0] : D+ *)
let dm_pin = 1             (* uo_out[1] : D- (complement) *)

(* one firmware: per symbol drive D+ and D- at the same cursor, then advance one
   bit period. Mirrors test/usb_ls/frame_to_prog (two SETs, zero-delay then P). *)
let build levels =
  let prog = ref [] in
  let add i = prog := i :: !prog in
  Array.iter (fun lvl ->
      let dp = if lvl = 1 then High else Low in
      let dm = if lvl = 1 then Low else High in
      add (set ~delay:0 ~pin:dp_pin dp);
      add (set ~delay:p ~pin:dm_pin dm))
    levels;
  let setc_idx = List.length !prog in
  add (setc ~counter:0 1);
  add (brnz ~counter:0 ~target:setc_idx);
  Array.of_list (List.rev !prog)

(* build_eop: a COMPLETE standard USB packet the chip drives on the pins, so an
   independent sigrok usb_packet decode (which only completes a packet on EOP) can
   recover PID/ADDR/ENDP/CRC. Frames: lead idle-J, the packet levels, then a real
   EOP = SE0 SE0 J (SE0 = BOTH D+ and D- low -- the ISA can drive that, breaking the
   usual D-=~D+ complement for two bit periods), then holds idle-J. EOP is genuine
   line framing emitted BY THE CHIP, not added in post. *)
let build_eop levels =
  let prog = ref [] in
  let add i = prog := i :: !prog in
  let drive_j () = add (set ~delay:0 ~pin:dp_pin Low);  add (set ~delay:p ~pin:dm_pin High) in
  let drive_k () = add (set ~delay:0 ~pin:dp_pin High); add (set ~delay:p ~pin:dm_pin Low)  in
  let drive_se0 () = add (set ~delay:0 ~pin:dp_pin Low); add (set ~delay:p ~pin:dm_pin Low) in
  for _ = 1 to 6 do drive_j () done;                 (* lead idle-J so sigrok sees idle->SOP *)
  Array.iter (fun lvl -> if lvl = 1 then drive_k () else drive_j ()) levels;
  drive_se0 (); drive_se0 ();                         (* EOP: two bit-times of SE0 *)
  drive_j ();                                          (* EOP end -> back to idle J *)
  let hold = List.length !prog in                      (* then hold idle-J forever *)
  add (set ~delay:p ~pin:dp_pin Low);
  add (setc ~counter:0 1);
  add (brnz ~counter:0 ~target:hold);
  Array.of_list (List.rev !prog)

(* model-level self-check: run the firmware on the emulator and read the D+/D-
   waveform back at each bit centre, exactly as the host-on-pins testbench will.
   Returns the recovered D+ level stream; also verifies D- = ~D+ at every centre. *)
let selfcheck levels prog =
  let evs = (Emu.run prog).Emu.events in
  let n = Array.length levels in
  let diff_ok = ref true and rec_bits = ref [] in
  for k = 0 to n - 1 do
    let t = k * p + p / 2 in
    let hp = Emu.is_high (Emu.level_at evs ~idle:Emu.L0 ~pin:dp_pin ~t) in
    let hm = Emu.is_high (Emu.level_at evs ~idle:Emu.L1 ~pin:dm_pin ~t) in
    if hp = hm then diff_ok := false;             (* D- must be the complement of D+ *)
    rec_bits := (if hp then 1 else 0) :: !rec_bits
  done;
  (List.rev !rec_bits, !diff_ok)

(* pack a bit list (LSB-first in sample order) into 32-bit words for the .exp file
   the testbench $readmemh's and compares against. *)
let pack_words bits =
  let n = List.length bits in
  let nwords = (n + 31) / 32 in
  let w = Array.make (max 1 nwords) 0 in
  List.iteri (fun k b -> if b = 1 then w.(k / 32) <- w.(k / 32) lor (1 lsl (k mod 32))) bits;
  w

type fw = { name : string; levels : int list; decode_ok : unit -> bool * string }

let () =
  let dir = if Array.length Sys.argv > 1 then Sys.argv.(1) else "." in
  Printf.printf "=== low-speed USB on the REAL SoC RTL : firmware generator ===\n";
  Printf.printf "    bit period P=%d ticks (660 ns ~= 667 ns low-speed bit @50 MHz, 20 ns/tick)\n\n" p;

  let my_addr = 0x0A in

  (* --- 1. SETUP token to our address --- *)
  let tok_syms = frame_syms (token_bits ~pid:pid_setup ~addr:my_addr ~endp:0) in
  let tok_levels = List.map (fun s -> if s = K then 1 else 0) tok_syms in

  (* --- 2. first GET_DESCRIPTOR DATA1 reply: the first 8 descriptor bytes --- *)
  let desc8 = [ 0x12;        (* bLength = 18 (full descriptor length) *)
                0x01;        (* bDescriptorType = DEVICE *)
                0x10; 0x01;  (* bcdUSB = 1.10 *)
                0x00;        (* bDeviceClass *)
                0x00;        (* bDeviceSubClass *)
                0x00;        (* bDeviceProtocol *)
                0x08 ]       (* bMaxPacketSize0 = 8 (low-speed) *) in
  let desc_syms = frame_syms (data_bits ~pid:pid_data1 ~payload:desc8) in
  let desc_levels = List.map (fun s -> if s = K then 1 else 0) desc_syms in

  let fws = [
    { name = "setup_token"; levels = tok_levels;
      decode_ok = (fun () ->
        match decode_token tok_levels with
        | Some (pid, a, e, ok) ->
          (pid = pid_setup && a = my_addr && e = 0 && ok,
           Printf.sprintf "PID=SETUP addr=0x%02X endp=%d CRC5=%s" a e (if ok then "OK" else "BAD"))
        | None -> (false, "decode failed")) };
    { name = "desc8_reply"; levels = desc_levels;
      decode_ok = (fun () ->
        match decode_data desc_levels (List.length desc8) with
        | Some (pid, bytes, ok) ->
          (pid = pid_data1 && ok && bytes = desc8,
           Printf.sprintf "PID=DATA1 bytes=[%s] CRC16=%s"
             (String.concat " " (List.map (Printf.sprintf "0x%02X") bytes))
             (if ok then "OK" else "BAD"))
        | None -> (false, "decode failed")) };
  ] in

  let manifest = open_out (Filename.concat dir "manifest.txt") in
  let any_fail = ref false in
  List.iter (fun fw ->
      let levels = Array.of_list fw.levels in
      let prog = build levels in
      let nwords = Array.length prog in
      let nsamp = Array.length levels in
      (* host-on-pins model: read D+/D- back at bit centres; D+ bits must equal the
         emitted levels and D- must be the complement of D+ throughout. *)
      let rec_bits, diff_ok = selfcheck levels prog in
      let exp_bits = fw.levels in
      let model_ok = rec_bits = exp_bits && diff_ok in
      (* host decode of the recovered bits back to a USB packet *)
      let dec_ok, dec_msg = fw.decode_ok () in
      if not (model_ok && dec_ok) then any_fail := true;
      (* write the program .hex *)
      let oc = open_out (Filename.concat dir (fw.name ^ ".hex")) in
      Array.iter (fun i -> Printf.fprintf oc "%08x\n" (Isa.encode i)) prog;
      close_out oc;
      (* write the expected recovered bit vector (.exp), 32-bit words LSB-first *)
      let words = pack_words exp_bits in
      let oe = open_out (Filename.concat dir (fw.name ^ ".exp")) in
      Array.iter (fun w -> Printf.fprintf oe "%08x\n" w) words;
      close_out oe;
      Printf.printf "  %-12s symbols=%-3d words=%-3d  host-on-pins:%s (D-=~D+:%s)  host-decode:%s  [%s]\n"
        fw.name nsamp nwords (if rec_bits = exp_bits then "recovered==emitted" else "MISMATCH")
        (if diff_ok then "ok" else "BAD") dec_msg (if model_ok && dec_ok then "OK" else "FAIL");
      (* manifest: name nwords nsamp nexpwords period *)
      Printf.fprintf manifest "%s %d %d %d %d\n" fw.name nwords nsamp (Array.length words) p)
    fws;
  close_out manifest;
  (* EOP-framed variants: full packet + real EOP, for independent sigrok usb_packet *)
  List.iter (fun (nm, levels) ->
      let prog = build_eop (Array.of_list levels) in
      let oc = open_out (Filename.concat dir (nm ^ ".hex")) in
      Array.iter (fun i -> Printf.fprintf oc "%08x\n" (Isa.encode i)) prog;
      close_out oc;
      Printf.printf "  %-14s words=%-3d  (full packet + SE0-SE0-J EOP + idle, for sigrok usb_packet)\n"
        nm (Array.length prog))
    [ "setup_eop", tok_levels; "desc_eop", desc_levels ];
  Printf.printf "\n  host/chip split: CRC5/CRC16, bit-stuffing and NRZI symbol values are HOST-computed;\n";
  Printf.printf "    the RTL does the NRZI LINE TIMING (it drives the J/K differential transitions on\n";
  Printf.printf "    uo_out[0]/[1] at the bit-period grid); the host model reads the pins and decodes.\n";
  if !any_fail then (Printf.eprintf "usb_rtl gen: a model-level check FAILED\n"; exit 1)
  else Printf.printf "\ngen: both USB firmwares built + host-on-pins + host-decode self-checked; .hex/.exp/manifest in %s\n" dir
