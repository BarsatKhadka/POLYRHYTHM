(* i2c_stress_test.ml -- C3 (I2C complete): a stress / scenario suite for I2C at
   the emulator level, built entirely from the frozen appointment ISA and checked
   by ONE independent, general I2C bus-decoder (an oracle that knows nothing about
   the firmware -- it recovers START/STOP/repeated-START, the 7-bit & 10-bit
   address forms, data bytes and ACK/NACK from the two-wire waveform alone).

   The two wires are modelled as REAL open-drain lines (architecture: SET value
   Low = drive 0, HiZ = release/float-high via the pull-up; is_high treats Lz as
   high -- the pull-up). The addressed device is a reactive input model fed to
   [Emu.run ~input]: it pulls SDA low for ACK on the 9th clock, and (clock-stretch)
   holds SCL low for a variable number of ticks after the controller releases it,
   stalling the controller's WAITPIN. The controller firmware uses BRPIN on SDA to
   branch on ACK vs NACK (recognize-direction, same as test/recognize). The bus
   level seen by the decoder is the wired-AND of the controller's drive and the
   device's drive, exactly as the physical bus behaves.

   Scenarios:
     1. 7-bit address write + data byte, with START and STOP.
     2. ACK vs NACK: device present pulls SDA low (ACK); absent leaves it high
        (NACK). Firmware BRANCHES on it; decoder distinguishes.
     3. Repeated START: addr, repeated-START, second addr -- both decoded.
     4. Clock stretching: device holds SCL low a variable number of ticks; WAITPIN
        stalls the controller; decoded data is identical for every stretch length.
     5. 10-bit addressing: the two-byte 11110xx form, decoded.
     6. Missing-device / NACK handling: firmware takes the NACK path. *)

open Isa

let fails = ref 0
let check name cond =
  Printf.printf "  [%s] %s\n" (if cond then "PASS" else "FAIL") name;
  if not cond then incr fails

(* ---- pins ---- *)
let sda = 4 and scl = 5 and ackpin = 6 and nackpin = 7 and unused = 8

(* ---- open-drain bit convention ---- *)
let g = 10 and hg = 5
let bit_val b = if b = 1 then HiZ else Low   (* 1 = release (float high); 0 = drive low *)

(* ============================================================= *)
(*  THE ORACLE: a general two-wire I2C decoder.                  *)
(*  Reconstructs the physical bus = wired-AND(controller drive,  *)
(*  device drive). Walks it tick-by-tick as an I2C state machine:*)
(*    - SDA falling while SCL high  = (repeated) START           *)
(*    - SDA rising  while SCL high  = STOP                       *)
(*    - otherwise data is latched on SCL rising, committed on    *)
(*      SCL falling (and discarded if a START/STOP intervenes).  *)
(*  Returns the bit segments between START/STOP boundaries.      *)
(* ============================================================= *)
let decode_i2c events input ~tmax =
  let scl_lvl t = Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:scl ~t) && input scl t in
  let sda_lvl t = Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:sda ~t) && input sda t in
  let segs = ref [] and acc = ref [] and pending = ref None in
  let pscl = ref true and psda = ref true in
  let close () = (if !acc <> [] then segs := List.rev !acc :: !segs); acc := [] in
  for t = 0 to tmax do
    let scl = scl_lvl t and sda = sda_lvl t in
    (if scl then begin
       if (not sda) && !psda then (pending := None; close ())      (* START   *)
       else if sda && not !psda then (pending := None; close ())   (* STOP    *)
     end);
    if scl && not !pscl then pending := Some (if sda then 1 else 0); (* SCL rise: latch *)
    (if (not scl) && !pscl then
       match !pending with Some b -> acc := b :: !acc; pending := None | None -> ());
    pscl := scl; psda := sda
  done;
  close ();
  List.rev !segs

(* split a segment into (byte, ack) nonets, MSB-first *)
let byte8 bits = List.fold_left (fun a b -> (a lsl 1) lor b) 0 bits  (* MSB-first, 8 bits *)
let rec group9 = function
  | b0 :: b1 :: b2 :: b3 :: b4 :: b5 :: b6 :: b7 :: ack :: rest ->
    let byte = List.fold_left (fun a b -> (a lsl 1) lor b) 0 [ b0; b1; b2; b3; b4; b5; b6; b7 ] in
    (byte, ack) :: group9 rest
  | _ -> []

let tmax events = Emu.last_time events + 5

(* ============================================================= *)
(*  LINEAR controller firmware (no ACK branch): generated from   *)
(*  the ISA, tracking time so the device's ACK windows are known.*)
(* ============================================================= *)
let lin_txn ?(repeated = false) ?(ack = true) bytes =
  let prog = ref [] and now = ref 0 and acks = ref [] in
  let emit instr d = prog := instr :: !prog; now := !now + d in
  let do_start () =
    emit (set ~pin:scl HiZ) 0;
    emit (set ~pin:sda ~delay:g HiZ) g;
    emit (set ~pin:sda ~delay:g Low) g;        (* SDA falls while SCL high = START *)
    emit (set ~pin:scl ~delay:g Low) g in
  let do_rstart () =
    emit (set ~pin:sda ~delay:hg HiZ) hg;      (* release SDA high (SCL low)     *)
    emit (set ~pin:scl ~delay:g HiZ) g;        (* SCL high                        *)
    emit (set ~pin:sda ~delay:g Low) g;        (* SDA falls while SCL high = Sr   *)
    emit (set ~pin:scl ~delay:g Low) g in
  let do_bit v =
    emit (set ~pin:sda ~delay:hg v) hg;        (* data valid while SCL low        *)
    emit (set ~pin:scl HiZ) 0;                 (* release clock (rises)           *)
    emit (waitpin ~pin:scl ~level:1) 0;        (* honour clock stretch            *)
    emit (set ~pin:scl ~delay:g HiZ) g;        (* hold high for g                 *)
    emit (set ~pin:scl ~delay:hg Low) hg in    (* drive clock low                 *)
  let do_byte b = List.iter (fun k -> do_bit (bit_val ((b lsr (7 - k)) land 1))) (List.init 8 Fun.id) in
  let do_ack () = let t0 = !now in acks := (t0, t0 + 2 * g) :: !acks; do_bit HiZ in
  let do_stop () =
    emit (set ~pin:sda ~delay:hg Low) hg;      (* SDA low, SCL low                *)
    emit (set ~pin:scl ~delay:g HiZ) g;        (* SCL high                        *)
    emit (set ~pin:sda ~delay:g HiZ) g in      (* SDA rises while SCL high = STOP *)
  do_start ();
  List.iteri (fun i b ->
      if i = 1 && repeated then do_rstart ();
      do_byte b;
      if ack then do_ack ()) bytes;
  do_stop ();
  (Array.of_list (List.rev !prog), List.rev !acks)

(* device that ACKs: pulls SDA low during the recorded ACK windows, releases SCL. *)
let dev_ack acks pin t =
  if pin = sda then not (List.exists (fun (a, b) -> t >= a && t < b) acks) else true

(* ============================================================= *)
(*  BRANCH controller firmware: BRPIN on SDA in the ACK slot,    *)
(*  records ACK/NACK on an output pin, and takes a different code *)
(*  path (ACK -> send data; NACK -> stop immediately).           *)
(* ============================================================= *)
let i2c_branch ~byte1 ~data =
  let bit_l v = [ set ~pin:sda ~delay:hg v; set ~pin:scl HiZ; waitpin ~pin:scl ~level:1;
                  set ~pin:scl ~delay:g HiZ; set ~pin:scl ~delay:hg Low ] in       (* 5 *)
  let start_l = [ set ~pin:scl HiZ; set ~pin:sda ~delay:g HiZ;
                  set ~pin:sda ~delay:g Low; set ~pin:scl ~delay:g Low ] in          (* 4 *)
  let stop_l = [ set ~pin:sda ~delay:hg Low; set ~pin:scl ~delay:g HiZ;
                 set ~pin:sda ~delay:g HiZ ] in                                      (* 3 *)
  let byte_l b = List.concat (List.init 8 (fun k -> bit_l (bit_val ((b lsr (7 - k)) land 1)))) in (* 40 *)
  let ack_pre = [ set ~pin:sda ~delay:hg HiZ;  (* release SDA for the device   *)
                  set ~pin:scl HiZ;            (* release clock (rises)         *)
                  waitpin ~pin:scl ~level:1;   (* honour stretch                *)
                  set ~pin:scl ~delay:g HiZ ] in (* hold high; BRPIN samples now *)   (* 4 *)
  let prefix = start_l @ byte_l byte1 @ ack_pre in
  let ack_path =
    [ set ~pin:ackpin ~delay:0 High; set ~pin:scl ~delay:hg Low ]    (* record ACK; end ack bit *)
    @ byte_l data @ bit_l HiZ                                        (* send data + its ack slot *)
    @ stop_l in
  let nack_path = [ set ~pin:nackpin ~delay:0 High; set ~pin:scl ~delay:hg Low ] @ stop_l in
  let lp = List.length prefix and la = List.length ack_path and ln = List.length nack_path in
  let brpin_idx = lp in
  let jump_end_idx = lp + 1 + la in
  let nack_start = jump_end_idx + 1 in
  let total = nack_start + ln in
  let prog =
    prefix
    @ [ brpin ~pin:sda ~level:1 ~target:nack_start ]   (* SDA HIGH (no ACK) -> NACK path *)
    @ ack_path
    @ [ brpin ~pin:unused ~level:1 ~target:total ]     (* unconditional (unused idle high) -> halt *)
    @ nack_path in
  assert (List.length prog = total);
  assert (brpin_idx = lp);
  Array.of_list prog

(* ============================================================= *)
let hx b = Printf.sprintf "0x%02X" b

let () =
  Printf.printf "=== I2C stress / scenario suite (open-drain, reactive device, one oracle) ===\n";

  (* ---------- 1. 7-bit address write + data byte ---------- *)
  let addr = 0x48 and data = 0x3C in
  let byte1 = (addr lsl 1) lor 0 in
  let prog, acks = lin_txn [ byte1; data ] in
  let ev = (Emu.run ~input:(dev_ack acks) prog).Emu.events in
  let segs = decode_i2c ev (dev_ack acks) ~tmax:(tmax ev) in
  (match segs with
   | [ seg ] ->
     (match group9 seg with
      | [ (b0, a0); (b1, a1) ] ->
        check (Printf.sprintf "1. 7-bit write: addr=%s rw=%d data=%s (ACK,ACK)"
                 (hx (b0 lsr 1)) (b0 land 1) (hx b1))
          (b0 lsr 1 = addr && b0 land 1 = 0 && b1 = data && a0 = 0 && a1 = 0)
      | _ -> check "1. 7-bit write: two nonets decoded" false)
   | _ -> check (Printf.sprintf "1. 7-bit write: single segment (got %d)" (List.length segs)) false);

  (* ---------- 2. ACK vs NACK (firmware branches) ---------- *)
  (* present: device pulls SDA low across the address ACK slot (BRPIN @205). *)
  let dev_present pin t = if pin = sda then not (t >= 188 && t < 213) else true in
  let prog2 = i2c_branch ~byte1 ~data in
  let ev_ack = (Emu.run ~input:dev_present prog2).Emu.events in
  let ev_nack = (Emu.run ~input:(fun _ _ -> true) prog2).Emu.events in
  let lvl events pin = Emu.is_high (Emu.level_at events ~idle:Emu.L0 ~pin ~t:1_000_000) in
  (* firmware observed the difference: records on different pins and takes different paths *)
  check "2. firmware branch: device present -> ACK pin set, NACK pin clear"
    (lvl ev_ack ackpin && not (lvl ev_ack nackpin));
  check "2. firmware branch: device absent  -> NACK pin set, ACK pin clear"
    (lvl ev_nack nackpin && not (lvl ev_nack ackpin));
  (* decoder distinguishes: ACK run clocks a data byte (2 nonets); NACK run stops after 1 *)
  let seg_ack = decode_i2c ev_ack dev_present ~tmax:(tmax ev_ack) in
  let seg_nack = decode_i2c ev_nack (fun _ _ -> true) ~tmax:(tmax ev_nack) in
  let n_ack = match seg_ack with [ s ] -> List.length (group9 s) | _ -> -1 in
  let n_nack = match seg_nack with [ s ] -> List.length (group9 s) | _ -> -1 in
  let addr_ack = match seg_ack with [ s ] -> (match group9 s with (b, _) :: _ -> b lsr 1 | _ -> -1) | _ -> -1 in
  let acked = match seg_ack with [ s ] -> (match group9 s with (_, a) :: _ -> a | _ -> -1) | _ -> -1 in
  let nacked = match seg_nack with [ s ] -> (match group9 s with (_, a) :: _ -> a | _ -> -1) | _ -> -1 in
  check (Printf.sprintf "2. decoder distinguishes: ACK bit=%d (dev) vs %d (none); addr=%s; nonets %d vs %d"
           acked nacked (hx addr_ack) n_ack n_nack)
    (acked = 0 && nacked = 1 && addr_ack = addr && n_ack = 2 && n_nack = 1);

  (* ---------- 3. Repeated START ---------- *)
  let a1 = 0x50 and a2 = 0x23 in
  let bw = (a1 lsl 1) lor 0 and br = (a2 lsl 1) lor 1 in
  let prog3, acks3 = lin_txn ~repeated:true [ bw; br ] in
  let ev3 = (Emu.run ~input:(dev_ack acks3) prog3).Emu.events in
  let segs3 = decode_i2c ev3 (dev_ack acks3) ~tmax:(tmax ev3) in
  (match segs3 with
   | [ s1; s2 ] ->
     let d1 = group9 s1 and d2 = group9 s2 in
     (match d1, d2 with
      | [ (x1, _) ], [ (x2, _) ] ->
        check (Printf.sprintf "3. repeated START: seg1 addr=%s rw=%d | seg2 addr=%s rw=%d"
                 (hx (x1 lsr 1)) (x1 land 1) (hx (x2 lsr 1)) (x2 land 1))
          (x1 lsr 1 = a1 && x1 land 1 = 0 && x2 lsr 1 = a2 && x2 land 1 = 1)
      | _ -> check "3. repeated START: one nonet per segment" false)
   | _ -> check (Printf.sprintf "3. repeated START: two segments (got %d)" (List.length segs3)) false);

  (* ---------- 4. Clock stretching ---------- *)
  (* device holds SCL low for [stretch] ticks after the controller releases it on
     bit 3 (released at t = 3g + 3*2g + hg = 95); WAITPIN stalls until it lets go. *)
  let stretch_byte = 0xA5 in
  let stretch_ok = ref true and decoded_vals = ref [] in
  List.iter (fun stretch ->
      let prog4, _ = lin_txn ~ack:false [ stretch_byte ] in
      let rel = 3 * g + 3 * 2 * g + hg in   (* = 95 *)
      let dev pin t = if pin = scl then not (t >= rel && t < rel + stretch) else true in
      let ev4 = (Emu.run ~input:dev prog4).Emu.events in
      let segs4 = decode_i2c ev4 dev ~tmax:(tmax ev4) in
      let got = match segs4 with
        | [ s ] when List.length s = 8 -> byte8 s   (* one byte, no ACK slot sent *)
        | _ -> -1 in
      decoded_vals := got :: !decoded_vals;
      if got <> stretch_byte then stretch_ok := false)
    [ 0; 5; 13; 27; 50 ];
  check (Printf.sprintf "4. clock stretch: 0x%02X decoded for stretches {0,5,13,27,50} -> {%s}"
           stretch_byte (String.concat ";" (List.rev_map hx !decoded_vals)))
    !stretch_ok;

  (* ---------- 5. 10-bit addressing ---------- *)
  let addr10 = 0x2A5 in
  let a98 = (addr10 lsr 8) land 0x3 and alo = addr10 land 0xFF in
  let first = 0xF0 lor (a98 lsl 1) lor 0 in     (* 11110 | A9A8 | R/W=0 *)
  let prog5, acks5 = lin_txn [ first; alo ] in
  let ev5 = (Emu.run ~input:(dev_ack acks5) prog5).Emu.events in
  let segs5 = decode_i2c ev5 (dev_ack acks5) ~tmax:(tmax ev5) in
  (match segs5 with
   | [ seg ] ->
     (match group9 seg with
      | [ (b0, _); (b1, _) ] ->
        let prefix5 = b0 lsr 3 and a98' = (b0 lsr 1) land 0x3 in
        let recovered = (a98' lsl 8) lor b1 in
        check (Printf.sprintf "5. 10-bit addr: prefix=%d (want 0x1E) addr=0x%03X (want 0x%03X)"
                 prefix5 recovered addr10)
          (prefix5 = 0x1E && recovered = addr10)
      | _ -> check "5. 10-bit addr: two nonets decoded" false)
   | _ -> check "5. 10-bit addr: single segment" false);

  (* ---------- 6. Missing-device / NACK handling ---------- *)
  (* reuse scenario-2 firmware with the device absent: assert the NACK path ran
     (nack pin set, ack pin clear, no data byte clocked out). *)
  check "6. missing device: firmware takes the NACK path (NACK pin set, no data byte, stops)"
    (lvl ev_nack nackpin && not (lvl ev_nack ackpin) && n_nack = 1);

  Printf.printf "  -- scenarios: 6/6 attempted --\n";
  if !fails = 0 then
    Printf.printf "i2c_stress: 7-bit write, ACK/NACK branch, repeated-START, clock-stretch, 10-bit, NACK-handling -- all generated from the frozen ISA on open-drain lines and recovered by one independent I2C decoder.\n"
  else (Printf.eprintf "i2c_stress: %d FAILED\n" !fails; exit 1)
