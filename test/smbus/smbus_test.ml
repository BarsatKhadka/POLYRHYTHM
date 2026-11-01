(* smbus_test.ml -- checklist item C4 (part 2 of 2): SMBus with PEC.

   SMBus is I2C plus two additions this test exercises:
     - a Packet Error Code (PEC) byte appended to a transaction: CRC-8 with
       polynomial 0x07, init 0x00, MSB-first over the slave-address byte,
       command byte and data byte(s);
     - a bus clock-low timeout: if SMBCLK is held low longer than the timeout,
       the transaction is considered failed and must be flagged.

   Discipline (same as test/i2c_stress): the two wires are open-drain (SET Low =
   drive 0, HiZ = release/float-high via the pull-up; Emu.is_high treats Lz as
   high). The firmware is built ONLY from Isa builders and run on Emu.run; one
   INDEPENDENT oracle recovers the bytes from the wired-AND waveform (the same
   two-wire I2C decode idea) and INDEPENDENTLY recomputes the PEC.

   Assertions:
     - PEC MATCH: the oracle's recomputed PEC equals the transmitted PEC byte.
     - PEC CATCHES CORRUPTION: a transaction whose data byte is corrupted but
       still carries the original (now-stale) PEC makes the recomputed PEC
       DISAGREE -- the single-bit error is caught.
     - TIMEOUT: a device that holds SCL low past the timeout is flagged by the
       oracle; a well-formed transaction is not. *)

open Isa

let fails = ref 0
let check name c =
  Printf.printf "  [%s] %s\n" (if c then "PASS" else "FAIL") name;
  if not c then incr fails

(* ---- pins / open-drain convention ---- *)
let sda = 4 and scl = 5
let g = 10 and hg = 5
let bit_val b = if b = 1 then HiZ else Low   (* 1 = release (float high); 0 = drive low *)

(* ============================================================= *)
(*  INDEPENDENT PEC: CRC-8, poly 0x07, init 0x00, MSB-first.     *)
(* ============================================================= *)
let crc8 bytes =
  List.fold_left (fun crc byte ->
      let crc = ref (crc lxor (byte land 0xFF)) in
      for _ = 1 to 8 do
        crc := if !crc land 0x80 <> 0 then ((!crc lsl 1) lxor 0x07) land 0xFF
               else (!crc lsl 1) land 0xFF
      done;
      !crc)
    0x00 bytes

(* ============================================================= *)
(*  GENERATOR: an SMBus write transaction built from the one ISA.*)
(*  START, then each byte MSB-first with an (unused, released)   *)
(*  ACK slot, then STOP.  Payload is caller-supplied so we can   *)
(*  inject a corrupted byte while keeping a stale PEC.           *)
(* ============================================================= *)
let smbus_write bytes =
  let prog = ref [] in
  let emit instr = prog := instr :: !prog in
  let do_start () =
    emit (set ~pin:scl HiZ);
    emit (set ~pin:sda ~delay:g HiZ);
    emit (set ~pin:sda ~delay:g Low);     (* SDA falls while SCL high = START *)
    emit (set ~pin:scl ~delay:g Low) in
  let do_bit v =
    emit (set ~pin:sda ~delay:hg v);      (* data valid while SCL low *)
    emit (set ~pin:scl HiZ);              (* release clock (rises) *)
    emit (set ~pin:scl ~delay:g HiZ);     (* hold high *)
    emit (set ~pin:scl ~delay:hg Low) in  (* drive clock low *)
  let do_byte b = List.iter (fun k -> do_bit (bit_val ((b lsr (7 - k)) land 1)))
      (List.init 8 Fun.id) in
  let do_ack () = do_bit HiZ in           (* released ACK slot (NACK-high; value unused) *)
  let do_stop () =
    emit (set ~pin:sda ~delay:hg Low);    (* SDA low, SCL low *)
    emit (set ~pin:scl ~delay:g HiZ);     (* SCL high *)
    emit (set ~pin:sda ~delay:g HiZ) in   (* SDA rises while SCL high = STOP *)
  do_start ();
  List.iter (fun b -> do_byte b; do_ack ()) bytes;
  do_stop ();
  Array.of_list (List.rev !prog)

(* ============================================================= *)
(*  THE ORACLE: a general two-wire I2C decoder (wired-AND of the *)
(*  controller drive and any device drive), the same idea as     *)
(*  test/i2c_stress. Returns bit-segments between START/STOP.     *)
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
       if (not sda) && !psda then (pending := None; close ())      (* START *)
       else if sda && not !psda then (pending := None; close ())   (* STOP  *)
     end);
    if scl && not !pscl then pending := Some (if sda then 1 else 0); (* SCL rise: latch *)
    (if (not scl) && !pscl then
       match !pending with Some b -> acc := b :: !acc; pending := None | None -> ());
    pscl := scl; psda := sda
  done;
  close ();
  List.rev !segs

let rec group9 = function
  | b0 :: b1 :: b2 :: b3 :: b4 :: b5 :: b6 :: b7 :: _ack :: rest ->
    let byte = List.fold_left (fun a b -> (a lsl 1) lor b) 0
        [ b0; b1; b2; b3; b4; b5; b6; b7 ] in
    byte :: group9 rest
  | _ -> []

let tmax events = Emu.last_time events + 5

(* INDEPENDENT clock-low timeout detector: longest continuous SCL-low run. *)
let timeout_ticks = 64
let scl_low_timeout events input ~tmax =
  let scl_lvl t = Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:scl ~t) && input scl t in
  let worst = ref 0 and run = ref 0 in
  for t = 0 to tmax do
    if scl_lvl t then run := 0
    else (incr run; if !run > !worst then worst := !run)
  done;
  (!worst > timeout_ticks, !worst)

let no_dev _ _ = true
let hx b = Printf.sprintf "0x%02X" b

(* decode the transmitted bytes of a program (no device driving the bus). *)
let decode_tx bytes_to_emit =
  let ev = (Emu.run (smbus_write bytes_to_emit)).Emu.events in
  match decode_i2c ev no_dev ~tmax:(tmax ev) with
  | [ seg ] -> group9 seg
  | _ -> []

(* ============================================================= *)
let () =
  Printf.printf
    "=== SMBus (C4): I2C + PEC (CRC-8), one independent oracle ===\n";

  let addr = 0x2C and command = 0x11 and data = 0x9E in
  let addr_w = (addr lsl 1) lor 0 in                 (* write transaction *)
  let payload = [ addr_w; command; data ] in
  let pec = crc8 payload in

  (* self-check the CRC-8 against the canonical SMBus example (0x00->0x00 etc.). *)
  check (Printf.sprintf "0. CRC-8 self-check: crc8[]=0x%02X, crc8[0x00]=0x%02X"
           (crc8 []) (crc8 [ 0x00 ]))
    (crc8 [] = 0x00 && crc8 [ 0x00 ] = 0x00);

  (* 1. PEC MATCH: emit payload + PEC, oracle recovers bytes & recomputes PEC. *)
  let rx = decode_tx (payload @ [ pec ]) in
  (match rx with
   | [ r_addr; r_cmd; r_data; r_pec ] ->
     let recomputed = crc8 [ r_addr; r_cmd; r_data ] in
     check (Printf.sprintf
              "1. PEC match: rx addr=%s cmd=%s data=%s pec=%s; recomputed=%s"
              (hx r_addr) (hx r_cmd) (hx r_data) (hx r_pec) (hx recomputed))
       (r_addr = addr_w && r_cmd = command && r_data = data
        && r_pec = pec && recomputed = r_pec)
   | _ ->
     check (Printf.sprintf "1. PEC match: 4 bytes decoded (got %d)" (List.length rx)) false);

  (* 2. PEC CATCHES CORRUPTION: flip one bit of the data byte but keep the OLD
        PEC on the wire; the oracle's recomputed PEC must now DISAGREE. *)
  let data_bad = data lxor 0x08 in
  let rx_bad = decode_tx [ addr_w; command; data_bad; pec ] in
  (match rx_bad with
   | [ r_addr; r_cmd; r_data; r_pec ] ->
     let recomputed = crc8 [ r_addr; r_cmd; r_data ] in
     check (Printf.sprintf
              "2. PEC catches corruption: data flipped %s->%s, wire pec=%s, recomputed=%s (DISAGREE)"
              (hx data) (hx r_data) (hx r_pec) (hx recomputed))
       (r_data = data_bad && r_pec = pec && recomputed <> r_pec)
   | _ ->
     check (Printf.sprintf "2. PEC catches corruption: 4 bytes decoded (got %d)"
              (List.length rx_bad)) false);

  (* 3. CLOCK-LOW TIMEOUT: a device that holds SCL low past the timeout is
        flagged; a well-formed transaction is not. *)
  let prog = smbus_write (payload @ [ pec ]) in
  let ev_ok = (Emu.run prog).Emu.events in
  let flagged_ok, worst_ok = scl_low_timeout ev_ok no_dev ~tmax:(tmax ev_ok) in
  let hold_lo, hold_hi = 40, 40 + 200 in
  let dev_hold pin t = if pin = scl then not (t >= hold_lo && t < hold_hi) else true in
  let ev_to = (Emu.run ~input:dev_hold prog).Emu.events in
  let flagged_to, worst_to =
    scl_low_timeout ev_to dev_hold ~tmax:(max (tmax ev_to) hold_hi) in
  check (Printf.sprintf
           "3. clock-low timeout: well-formed txn worst-low=%d not flagged; held-low txn worst-low=%d flagged (thr=%d)"
           worst_ok worst_to timeout_ticks)
    ((not flagged_ok) && flagged_to);

  if !fails = 0 then
    Printf.printf
      "smbus: C4 SMBus -- transaction generated from the frozen ISA on open-drain \
       lines; independent oracle recovers the bytes, confirms the PEC (CRC-8 0x07) \
       matches, catches a corrupted data byte via PEC disagreement, and flags an \
       SMBus clock-low timeout.\n"
  else (Printf.eprintf "smbus: %d FAILED\n" !fails; exit 1)
