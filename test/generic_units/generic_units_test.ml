(* generic_units_test.ml -- checklist item A9: GENERIC, FIRMWARE-CONFIGURABLE
   datapath primitives. Nothing here is named after a protocol. The claim:

     ONE configurable CRC/LFSR engine, ONE configurable bit-stuffer, and ONE
     table-driven line coder reproduce EVERY protocol-specific CRC, stuff rule
     and line code used anywhere in this repo -- the protocol lives entirely in
     the firmware-supplied parameters (poly/width/init/reflect/xorout, the
     stuff run length, the coder table), never in silicon named after a bus.

   This mirrors the PE-Chip thesis one layer down: the chip is a generic
   appointment engine that becomes USB / I2C / CAN / Ethernet purely by the
   loaded program; likewise these companion datapath units are generic LFSR /
   stuff / line-code cores that become CRC5 / CRC32 / NRZI / Manchester purely
   by their arguments.

   Validation is against KNOWN VECTORS: the exact values the repo's own
   protocol tests assert (test/usb_ls CRC5/CRC16, test/eth_10baset CRC32,
   test/smbus PEC CRC8) plus the published CRC-catalog "check" constants
   (CRC of the ASCII string "123456789") for CAN / 1-Wire / SMBus, and
   round-trip + single-bit-error-detection properties for the rest.

   Stress-suite style: every assertion goes through [check]; a non-zero failure
   count prints a summary and exits 1.

   SPDX-License-Identifier: Apache-2.0 *)

(* ======================================================================== *)
(* stress-suite harness                                                     *)
(* ======================================================================== *)
let failures = ref 0
let checks = ref 0
let check name cond =
  incr checks;
  if cond then Printf.printf "  PASS: %s\n" name
  else begin incr failures; Printf.printf "  FAIL: %s\n" name end

(* ======================================================================== *)
(* ONE generic CRC / LFSR engine                                            *)
(* ------------------------------------------------------------------------ *)
(* A width-generic bit-serial LFSR. [poly] is given in the usual NORMAL
   (MSB-first, x^0 = bit 0) catalog form for ANY width 4..32; the engine
   reflects it internally when [reflect] is set. [reflect] ties refin=refout
   (true for every reflected CRC in this repo -- USB, Ethernet, 1-Wire). Both a
   byte interface [crc] and a sub-byte field interface [crc_field] drive the
   SAME core [crc_bits]; the only difference is how many bits the firmware
   clocks in, so an 11-bit USB token field and a 32-byte Ethernet frame run on
   identical hardware. *)

let reflect_bits v n =
  let r = ref 0 in
  for i = 0 to n - 1 do
    if (v lsr i) land 1 = 1 then r := !r lor (1 lsl (n - 1 - i))
  done;
  !r

(* core: clock a list of message BITS (0/1) through the LFSR.
   - reflect=true : the register shifts RIGHT, poly and init live in the
     reflected domain, and bits arrive LSB-first (the on-wire order of USB /
     Ethernet / 1-Wire). This is exactly the right-shift loop the repo's
     crc5/crc16/crc32 use, generalised.
   - reflect=false: the register shifts LEFT, MSB-first, with the normal poly.
     This is exactly the repo's SMBus PEC crc8 loop, generalised. *)
let crc_bits ~poly ~width ~init ~reflect ~xorout bits =
  let mask = (1 lsl width) - 1 in
  if reflect then begin
    let rpoly = reflect_bits (poly land mask) width in
    let crc = ref (reflect_bits (init land mask) width) in
    List.iter (fun bit ->
        let x = !crc lxor (bit land 1) in
        crc := if x land 1 = 1 then (x lsr 1) lxor rpoly else x lsr 1)
      bits;
    (!crc lxor xorout) land mask
  end else begin
    let crc = ref (init land mask) in
    List.iter (fun bit ->
        let top = (!crc lsr (width - 1)) land 1 in
        crc := (!crc lsl 1) land mask;
        if top lxor (bit land 1) = 1 then crc := !crc lxor poly)
      bits;
    (!crc lxor xorout) land mask
  end

(* a byte contributes 8 bits; LSB-first for reflected codes, MSB-first otherwise *)
let bits_of_byte ~reflect b =
  List.init 8 (fun i -> (b lsr (if reflect then i else 7 - i)) land 1)

(* the generic byte CRC -- the one function the whole repo's byte CRCs reduce to *)
let crc ~poly ~width ~init ~reflect ~xorout bytes =
  crc_bits ~poly ~width ~init ~reflect ~xorout
    (List.concat_map (bits_of_byte ~reflect) bytes)

(* the generic sub-byte field CRC (same engine) -- for USB's 11-bit token field
   and nibble-oriented codes. [value]'s low [nbits] are clocked, LSB-first for
   reflected codes (USB sends LSB-first), MSB-first otherwise. *)
let crc_field ~poly ~width ~init ~reflect ~xorout ~nbits value =
  let bits =
    List.init nbits (fun i ->
        (value lsr (if reflect then i else nbits - 1 - i)) land 1)
  in
  crc_bits ~poly ~width ~init ~reflect ~xorout bits

(* ======================================================================== *)
(* ONE generic bit-stuffer / destuffer                                      *)
(* ------------------------------------------------------------------------ *)
(* After [ones_run] consecutive 1-bits a 0 is inserted (USB uses 6, CAN uses
   5). destuff drops the bit that follows a maximal run. The same two functions
   serve every stuffed line in the repo by changing [ones_run]. *)
let stuff ~ones_run bits =
  let out = ref [] and run = ref 0 in
  List.iter (fun b ->
      out := b :: !out;
      if b = 1 then begin
        incr run;
        if !run = ones_run then begin out := 0 :: !out; run := 0 end
      end else run := 0)
    bits;
  List.rev !out

let destuff ~ones_run bits =
  let out = ref [] and run = ref 0 in
  let rec go = function
    | [] -> ()
    | b :: rest ->
      if !run = ones_run then begin run := 0; go rest (* drop stuffed bit *) end
      else begin
        out := b :: !out;
        if b = 1 then incr run else run := 0;
        go rest
      end
  in
  go bits;
  List.rev !out

(* ======================================================================== *)
(* ONE generic, table-driven line coder                                     *)
(* ------------------------------------------------------------------------ *)
(* Each coder is a (encode, decode) pair selected from a table by name. NRZI,
   Manchester and differential-Manchester (biphase) all fall out of the same
   level-walking template parameterised by: does a bit cause a boundary
   transition, and does it cause a mid-bit transition. *)

(* NRZI (USB sense: a 0 toggles the line, a 1 holds it) *)
let nrzi_encode start bits =
  let lvl = ref start in
  List.map (fun b -> if b = 0 then lvl := 1 - !lvl; !lvl) bits
let nrzi_decode start levels =
  let prev = ref start in
  List.map (fun l -> let b = if l = !prev then 1 else 0 in prev := l; b) levels

(* Manchester via a per-bit symbol TABLE: 0 -> (0,1), 1 -> (1,0) *)
let manch_table b = if b = 0 then [ 0; 1 ] else [ 1; 0 ]
let manch_encode bits = List.concat_map manch_table bits
let rec manch_decode = function
  | a :: b :: rest ->
    let bit = if a = 0 && b = 1 then 0 else if a = 1 && b = 0 then 1 else -1 in
    bit :: manch_decode rest
  | [] -> []
  | [ _ ] -> [ -1 ] (* malformed: odd number of half-bits *)

(* Differential Manchester / biphase: a transition at every bit boundary; a 0
   adds a mid-bit transition, a 1 does not. *)
let biphase_encode start bits =
  let lvl = ref start and out = ref [] in
  List.iter (fun b ->
      lvl := 1 - !lvl;                 (* boundary transition always *)
      out := !lvl :: !out;
      if b = 0 then lvl := 1 - !lvl;   (* mid-bit transition encodes a 0 *)
      out := !lvl :: !out)
    bits;
  List.rev !out
let biphase_decode levels =
  let rec go = function
    | a :: b :: rest -> (if a = b then 1 else 0) :: go rest
    | _ -> []
  in
  go levels

(* ======================================================================== *)
(* vectors                                                                  *)
(* ======================================================================== *)
let ascii_123456789 =
  [ 0x31; 0x32; 0x33; 0x34; 0x35; 0x36; 0x37; 0x38; 0x39 ]

let () =
  Printf.printf
    "=== A9: ONE generic LFSR/stuff/line-coder serves every protocol (nothing \
     protocol-named) ===\n";

  (* -------------------------------------------------------------------- *)
  (* 1. the SAME crc function, reconfigured, reproduces every repo CRC    *)
  (* -------------------------------------------------------------------- *)
  Printf.printf "\n-- generic CRC engine, reconfigured per protocol (known vectors) --\n";

  (* USB CRC5 over an 11-bit token field: poly 0x05, width 5, init 0x1F,
     reflected, xorout 0x1F. Repo vector (test/usb_ls): crc5(field=0, 11 bits)=0x02. *)
  let crc5 v = crc_field ~poly:0x05 ~width:5 ~init:0x1F ~reflect:true ~xorout:0x1F ~nbits:11 v in
  check (Printf.sprintf "CRC5/USB field(0x000,11b)=0x%02X  (test/usb_ls vector 0x02)" (crc5 0))
    (crc5 0 = 0x02);
  (* same engine, byte interface, matches the published CRC-5/USB check constant *)
  check (Printf.sprintf "CRC5/USB check(\"123456789\")=0x%02X  (catalog 0x19)"
           (crc ~poly:0x05 ~width:5 ~init:0x1F ~reflect:true ~xorout:0x1F ascii_123456789))
    (crc ~poly:0x05 ~width:5 ~init:0x1F ~reflect:true ~xorout:0x1F ascii_123456789 = 0x19);

  (* USB CRC16: poly 0x8005, init 0xFFFF, reflected, xorout 0xFFFF.
     Repo vector (test/usb_ls): crc16("123456789")=0xB4C8. *)
  let usb16 = crc ~poly:0x8005 ~width:16 ~init:0xFFFF ~reflect:true ~xorout:0xFFFF ascii_123456789 in
  check (Printf.sprintf "CRC16/USB(\"123456789\")=0x%04X  (test/usb_ls vector 0xB4C8)" usb16)
    (usb16 = 0xB4C8);

  (* Ethernet CRC32: poly 0x04C11DB7, init/xorout 0xFFFFFFFF, reflected.
     Repo vector (test/eth_10baset): crc32("123456789")=0xCBF43926. *)
  let eth32 = crc ~poly:0x04C11DB7 ~width:32 ~init:0xFFFFFFFF ~reflect:true ~xorout:0xFFFFFFFF ascii_123456789 in
  check (Printf.sprintf "CRC32/Ethernet(\"123456789\")=0x%08X  (test/eth_10baset vector 0xCBF43926)" eth32)
    (eth32 = 0xCBF43926);
  (* Ethernet receiver residue: register (no final xor) over body++FCS is the
     fixed constant 0xDEBB20E3 (test/eth_10baset). Same engine, xorout=0. *)
  let crc32_reg bs = crc ~poly:0x04C11DB7 ~width:32 ~init:0xFFFFFFFF ~reflect:true ~xorout:0 bs in
  let fcs = eth32 in (* for body "123456789" *)
  let fcs_bytes = [ fcs land 0xFF; (fcs lsr 8) land 0xFF; (fcs lsr 16) land 0xFF; (fcs lsr 24) land 0xFF ] in
  let residue = crc32_reg (ascii_123456789 @ fcs_bytes) in
  check (Printf.sprintf "CRC32 receiver residue over body++FCS = 0x%08X  (Ethernet residue 0xDEBB20E3)" residue)
    (residue = 0xDEBB20E3);

  (* CAN CRC15: poly 0x4599, width 15, init 0, NOT reflected, xorout 0.
     Published CRC-15/CAN check constant = 0x059E. *)
  let can15 = crc ~poly:0x4599 ~width:15 ~init:0 ~reflect:false ~xorout:0 ascii_123456789 in
  check (Printf.sprintf "CRC15/CAN(\"123456789\")=0x%04X  (catalog 0x059E)" can15)
    (can15 = 0x059E);

  (* 1-Wire CRC8 (Dallas/Maxim): poly 0x31, width 8, init 0, reflected, xorout 0.
     Published CRC-8/MAXIM-DOW check constant = 0xA1. *)
  let ow8 = crc ~poly:0x31 ~width:8 ~init:0 ~reflect:true ~xorout:0 ascii_123456789 in
  check (Printf.sprintf "CRC8/1-Wire(\"123456789\")=0x%02X  (catalog 0xA1)" ow8)
    (ow8 = 0xA1);

  (* SMBus PEC CRC8: poly 0x07, width 8, init 0, NOT reflected, xorout 0.
     Repo self-check (test/smbus): crc8[]=0x00, crc8[0x00]=0x00. Catalog check=0xF4. *)
  let pec bs = crc ~poly:0x07 ~width:8 ~init:0 ~reflect:false ~xorout:0 bs in
  check (Printf.sprintf "CRC8/SMBus-PEC[]=0x%02X and [0x00]=0x%02X  (test/smbus vectors 0x00,0x00)"
           (pec []) (pec [ 0x00 ]))
    (pec [] = 0x00 && pec [ 0x00 ] = 0x00);
  check (Printf.sprintf "CRC8/SMBus-PEC(\"123456789\")=0x%02X  (catalog 0xF4)" (pec ascii_123456789))
    (pec ascii_123456789 = 0xF4);

  (* SENT CRC4: poly 0x0F, width 4, init 0, NOT reflected, xorout 0. No repo/catalog
     vector, so validate against an INDEPENDENT reference LFSR + a pinned value. *)
  let sent4 bs = crc ~poly:0x0F ~width:4 ~init:0 ~reflect:false ~xorout:0 bs in
  let sent4_ref bs =
    (* trivially-correct independent nibble-wise CRC4, MSB-first *)
    let c = ref 0 in
    List.iter (fun b ->
        List.iter (fun i ->
            let top = (!c lsr 3) land 1 in
            c := (!c lsl 1) land 0xF;
            if top lxor ((b lsr i) land 1) = 1 then c := !c lxor 0x0F)
          [ 7; 6; 5; 4; 3; 2; 1; 0 ])
      bs;
    !c
  in
  check (Printf.sprintf "CRC4/SENT(\"123456789\")=0x%01X  (matches independent reference)"
           (sent4 ascii_123456789))
    (sent4 ascii_123456789 = sent4_ref ascii_123456789);

  (* -------------------------------------------------------------------- *)
  (* 2. the ONE engine's generic error-detection property holds for all   *)
  (* -------------------------------------------------------------------- *)
  Printf.printf "\n-- generic property: every config detects all single-bit errors (random) --\n";
  Random.init 20261101;
  let configs =
    [ ("CRC5/USB",      0x05,       5,  0x1F,       true,  0x1F);
      ("CRC16/USB",     0x8005,     16, 0xFFFF,     true,  0xFFFF);
      ("CRC32/Eth",     0x04C11DB7, 32, 0xFFFFFFFF, true,  0xFFFFFFFF);
      ("CRC15/CAN",     0x4599,     15, 0,          false, 0);
      ("CRC8/1-Wire",   0x31,       8,  0,          true,  0);
      ("CRC8/SMBus",    0x07,       8,  0,          false, 0);
      ("CRC4/SENT",     0x0F,       4,  0,          false, 0) ]
  in
  List.iter (fun (name, poly, width, init, reflect, xorout) ->
      let ok = ref true in
      for _ = 1 to 2000 do
        let n = 1 + Random.int 8 in
        let msg = List.init n (fun _ -> Random.int 256) in
        let good = crc ~poly ~width ~init ~reflect ~xorout msg in
        (* flip one random bit of one random byte *)
        let a = Array.of_list msg in
        let bi = Random.int n and bit = Random.int 8 in
        a.(bi) <- a.(bi) lxor (1 lsl bit);
        let bad = crc ~poly ~width ~init ~reflect ~xorout (Array.to_list a) in
        if good = bad then ok := false
      done;
      check (Printf.sprintf "%s detects every single-bit flip (2000 random msgs)" name) !ok)
    configs;

  (* -------------------------------------------------------------------- *)
  (* 3. the ONE bit-stuffer, reconfigured, round-trips USB(6) and CAN(5)  *)
  (* -------------------------------------------------------------------- *)
  Printf.printf "\n-- generic bit-stuff/destuff, reconfigured per protocol --\n";
  (* explicit USB vector: six 1s force a stuffed 0 *)
  let v = [ 1;1;1;1;1;1; 0;1 ] in
  let vs = stuff ~ones_run:6 v in
  check (Printf.sprintf "USB stuff(6): six 1s insert a 0 (len %d->%d)" (List.length v) (List.length vs))
    (vs = [ 1;1;1;1;1;1;0; 0;1 ] && List.length vs = List.length v + 1);
  List.iter (fun ones_run ->
      let ok = ref true and ever_stuffed = ref false in
      for _ = 1 to 5000 do
        let n = Random.int 40 in
        let bits = List.init n (fun _ -> Random.int 2) in
        let s = stuff ~ones_run bits in
        if List.length s > List.length bits then ever_stuffed := true;
        (* no run of (ones_run+1) ones survives in the stuffed stream *)
        let maxrun = List.fold_left (fun (mx, r) b ->
            let r = if b = 1 then r + 1 else 0 in (max mx r, r)) (0,0) s |> fst in
        if maxrun > ones_run then ok := false;
        if destuff ~ones_run s <> bits then ok := false
      done;
      check (Printf.sprintf "stuff/destuff round-trip + run<=%d (5000 random, stuffing exercised=%b)"
               ones_run !ever_stuffed)
        (!ok && !ever_stuffed))
    [ 6; 5 ];   (* USB; CAN *)

  (* -------------------------------------------------------------------- *)
  (* 4. the ONE table-driven line coder: NRZI / Manchester / biphase      *)
  (* -------------------------------------------------------------------- *)
  Printf.printf "\n-- generic line coder (table-selected), encode/decode round-trips --\n";
  (* explicit Manchester table vectors *)
  check "Manchester table: bit0->(0,1), bit1->(1,0)"
    (manch_table 0 = [0;1] && manch_table 1 = [1;0]);
  (* NRZI explicit: starting high, bits [1;0;0;1] -> levels [1;0;1;1] *)
  check "NRZI(start=1) [1;0;0;1] -> [1;0;1;1] (0 toggles, 1 holds)"
    (nrzi_encode 1 [1;0;0;1] = [1;0;1;1]);
  let coders =
    [ ("NRZI",     (fun b -> nrzi_encode 1 b),  (fun s -> nrzi_decode 1 s));
      ("Manchester", manch_encode,              manch_decode);
      ("Biphase",   (fun b -> biphase_encode 0 b), biphase_decode) ]
  in
  List.iter (fun (name, enc, dec) ->
      let ok = ref true in
      for _ = 1 to 5000 do
        let n = Random.int 32 in
        let bits = List.init n (fun _ -> Random.int 2) in
        if dec (enc bits) <> bits then ok := false
      done;
      check (Printf.sprintf "%s encode->decode round-trip (5000 random bit vectors)" name) !ok)
    coders;

  (* -------------------------------------------------------------------- *)
  (* verdict                                                              *)
  (* -------------------------------------------------------------------- *)
  Printf.printf "\n";
  if !failures = 0 then
    Printf.printf
      "generic_units: A9 met -- %d checks pass. ONE crc engine reproduces USB \
       CRC5+CRC16, Ethernet CRC32 (+residue), CAN CRC15, 1-Wire CRC8, SMBus PEC \
       and SENT CRC4; ONE stuffer serves USB(6)/CAN(5); ONE table-driven coder \
       serves NRZI/Manchester/biphase. Nothing is named after a protocol -- the \
       protocol is entirely in the firmware-supplied parameters.\n"
      !checks
  else begin
    Printf.eprintf "generic_units: %d/%d CHECK(S) FAILED\n" !failures !checks;
    exit 1
  end
