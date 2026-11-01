(* breadth4_test.ml -- checklist item D4: MORE of the hostile protocol set.

   test/breadth3 already covers four of the D4 hostile list -- DHT22, Sony SIRC,
   HX711 and TM1637 (plus N64/GameCube joybus) -- so this batch does NOT repeat
   them. It implements the three that breadth3 does NOT touch:

     - 3-wire shared-data SPI : SI/SO on ONE pin with a direction turnaround
                                (host drives the command, releases HiZ, device
                                drives the reply back on the SAME wire).
     - 1-Wire OVERDRIVE       : standard 1-Wire structure (reset + presence +
                                pulse-width write slots) at ~1/10 the timing.
                                Distinct from the standard-speed 1-Wire in
                                test/protocols (which has no reset/presence and
                                uses the 60/6 us slot ratio).
     - HDQ (TI single-wire)   : a break pulse then ~190 us bit windows whose
                                LOW-time carries the datum, LSB-first.

   Same discipline as breadth / breadth2 / breadth3: every frame is GENERATED
   purely from the appointment-ISA (only Isa builders), run on Emu.run, and read
   back by an INDEPENDENT oracle (written from the datasheet timing, not from the
   generator) that asserts a round-trip.

   Honesty note (STANDARD.md S6), tied to ROADMAP A2/A3/A11:
     All three are single-wire / shared-wire protocols where, in a REAL exchange,
     the PE-Chip-as-master would have to READ the device's reply (3-wire SPI's
     returned byte, 1-Wire's presence/read-slot, HDQ's response) by sampling the
     line in a timed window. That timed capture back into a word is exactly
     ROADMAP A3 (input appointments: "at time t, capture pin"), which is still
     unimplemented -- WAITPIN/BRPIN can TEST a level but cannot timestamp-capture
     a multi-bit word without per-protocol glue. So here the DRIVE side (and the
     HiZ turnaround / reset / break, all in-ISA) round-trips fully: the firmware
     emits the whole waveform (playing the device role for the reply phase too)
     and the independent oracle recovers every byte -- the same convention under
     which breadth3 counts HX711's DOUT and TM1637's ACK. The master-READ half of
     each is emit-modelled-as-device and blocked on A3 for a true in-silicon
     recognizer. (A2 atomic multi-pin would additionally let clk+data co-drive in
     one appointment instead of the 1-tick skew we use, and A11 read-while-drive
     would let the master detect contention on the shared wire during turnaround;
     neither is required for the waveform round-trip below.)

   Microsecond timings are scaled to integer ticks keeping the decode RATIOS. *)

open Isa

let fails = ref 0
let check name c = Printf.printf "  [%s] %s\n" (if c then "PASS" else "FAIL") name; if not c then incr fails
let run p = (Emu.run p).Emu.events
let pin_arr events ~pin = Array.of_list (List.filter (fun (e : Emu.event) -> e.pin = pin) events)
let rising events ~pin ~idle =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = pin) events in
  let acc = ref [] and prev = ref idle in
  List.iter (fun (e : Emu.event) -> if (not (Emu.is_high !prev)) && Emu.is_high e.v then acc := e.t :: !acc; prev := e.v) evs;
  List.rev !acc
let take n l = let rec go k = function x :: tl when k > 0 -> x :: go (k-1) tl | _ -> [] in go n l
let drop n l = let rec go k = function _ :: tl when k > 0 -> go (k-1) tl | r -> r in go n l
let show bits = String.concat "" (List.map string_of_int bits)
let has_hiz events ~pin = List.exists (fun (e : Emu.event) -> e.pin = pin && e.v = Emu.Lz) events

(* ---------------------------------------------------------------------------
   1. 3-wire shared-data SPI.  One shared SI/SO pin plus a clock.  The host
   drives an 8-bit command MSB-first (clocking it), then RELEASES the shared pin
   (HiZ) -- the direction turnaround -- and the device drives an 8-bit reply back
   on the same pin while the host keeps clocking.  Idle clock low.
   --------------------------------------------------------------------------- *)
let tw_sck = 0 and tw_sio = 1 and tw_g = 5
let tw3spi cmd reply =
  let clocked_bit b = [ set ~pin:tw_sio ~delay:1 (if b = 1 then High else Low)
                      ; set ~pin:tw_sck ~delay:tw_g High
                      ; set ~pin:tw_sck ~delay:tw_g Low ] in
  Array.of_list (
    (* phase 1: host drives command, MSB-first *)
    List.concat_map (fun k -> clocked_bit ((cmd lsr (7 - k)) land 1)) (List.init 8 Fun.id)
    (* direction turnaround: host releases the shared wire *)
    @ [ set ~pin:tw_sio ~delay:tw_g HiZ ]
    (* phase 2: device drives the reply back on the SAME wire, MSB-first *)
    @ List.concat_map (fun k -> clocked_bit ((reply lsr (7 - k)) land 1)) (List.init 8 Fun.id))
let dec_tw3spi e =
  let edges = rising e ~pin:tw_sck ~idle:Emu.L0 in
  let sample tr = if Emu.is_high (Emu.level_at e ~idle:Emu.L0 ~pin:tw_sio ~t:tr) then 1 else 0 in
  let word edges = List.fold_left (fun acc tr -> (acc lsl 1) lor sample tr) 0 edges in
  let cmd = word (take 8 edges) in
  let reply = word (take 8 (drop 8 edges)) in
  (cmd, reply, has_hiz e ~pin:tw_sio)

(* ---------------------------------------------------------------------------
   2. 1-Wire OVERDRIVE.  Open-drain single wire, idle high.  A long reset-low,
   then a presence pulse (device pulls low), then LSB-first write slots where the
   LOW-time is the datum: write-1 = short low, write-0 = long low, each in a
   fixed ~9-tick slot.  Overdrive == standard 1-Wire / ~10.
   --------------------------------------------------------------------------- *)
let od = 0
let od_reset = 48 and od_relreset = 10         (* reset-low >> any data low *)
let od_pres = 8 and od_relpres = 20            (* presence pulse the master would sample *)
let od_slot = 9 and od_low1 = 1 and od_low0 = 8
let ow_overdrive byte =
  Array.of_list (
    [ set ~pin:od ~delay:od_reset Low;  set ~pin:od ~delay:od_relreset High   (* reset *)
    ; set ~pin:od ~delay:od_pres Low;   set ~pin:od ~delay:od_relpres High ]  (* presence *)
    @ List.concat_map (fun k ->
        let low = if (byte lsr k) land 1 = 1 then od_low1 else od_low0 in
        [ set ~pin:od ~delay:low Low; set ~pin:od ~delay:(od_slot - low) High ])
        (List.init 8 Fun.id))
let dec_ow_overdrive e =
  let a = pin_arr e ~pin:od in
  let low_w i = a.(2*i + 1).Emu.t - a.(2*i).Emu.t in
  let reset_ok = low_w 0 >= 2 * od_low0 in        (* pair 0 = reset, must dwarf a data low *)
  let presence_ok = let w = low_w 1 in w > 0 && w < od_reset in  (* pair 1 = presence *)
  let byte = ref 0 in
  for k = 0 to 7 do
    (* pairs 2.. are the write slots; short low = 1 *)
    if low_w (k + 2) <= (od_low1 + od_low0) / 2 then byte := !byte lor (1 lsl k)
  done;
  (!byte, reset_ok, presence_ok)

(* ---------------------------------------------------------------------------
   3. HDQ (TI single-wire).  Idle high.  A break pulse (long low) then fixed-
   width bit windows (~190 us) whose LOW-time carries the datum: write-1 = short
   low, write-0 = long low, LSB-first.  (Scaled 1 us -> 0.1 tick to keep the
   window modest while preserving the low-time ratio.)
   --------------------------------------------------------------------------- *)
let hdq = 0
let hdq_break = 40 and hdq_win = 19 and hdq_low1 = 5 and hdq_low0 = 12
let hdq_frame byte =
  Array.of_list (
    [ set ~pin:hdq ~delay:hdq_break Low; set ~pin:hdq ~delay:hdq_win High ]  (* break + recovery *)
    @ List.concat_map (fun k ->
        let low = if (byte lsr k) land 1 = 1 then hdq_low1 else hdq_low0 in
        [ set ~pin:hdq ~delay:low Low; set ~pin:hdq ~delay:(hdq_win - low) High ])
        (List.init 8 Fun.id))
let dec_hdq e =
  let a = pin_arr e ~pin:hdq in
  let low_w i = a.(2*i + 1).Emu.t - a.(2*i).Emu.t in
  let break_ok = low_w 0 >= hdq_low0 + hdq_low1 in   (* pair 0 = break, longer than any bit low *)
  let byte = ref 0 in
  for k = 0 to 7 do
    if low_w (k + 1) <= (hdq_low1 + hdq_low0) / 2 then byte := !byte lor (1 lsl k)
  done;
  (!byte, break_ok)

let () =
  Printf.printf "=== breadth blitz, batch 4: more of the D4 hostile set (3-wire SPI, 1-Wire overdrive, HDQ) ===\n";

  (* 3-wire shared-data SPI: command 0x9C out, reply 0x3B back on the same wire *)
  let cmd = 0x9C and reply = 0x3B in
  let (gc, gr, turned) = dec_tw3spi (run (tw3spi cmd reply)) in
  check (Printf.sprintf "3wire-SPI cmd 0x%02X -> 0x%02X, reply 0x%02X -> 0x%02X, turnaround=%b"
           cmd gc reply gr turned)
    (gc = cmd && gr = reply && turned);

  (* 1-Wire overdrive: a byte through reset + presence + overdrive write slots *)
  let ow_v = 0xB4 in
  let (gv, rok, pok) = dec_ow_overdrive (run (ow_overdrive ow_v)) in
  check (Printf.sprintf "1Wire-OD 0x%02X -> 0x%02X (reset=%b presence=%b)" ow_v gv rok pok)
    (gv = ow_v && rok && pok);

  (* HDQ: a byte through a break + LSB-first low-width bit windows *)
  let hdq_v = 0x6D in
  let (hv, bok) = dec_hdq (run (hdq_frame hdq_v)) in
  check (Printf.sprintf "HDQ      0x%02X -> 0x%02X (break=%b)" hdq_v hv bok)
    (hv = hdq_v && bok);

  (* a second HDQ value to show the low-width decode, not a fixed schedule *)
  let hdq_v2 = 0xA1 in
  let (hv2, bok2) = dec_hdq (run (hdq_frame hdq_v2)) in
  check (Printf.sprintf "HDQ      0x%02X -> 0x%02X [%s] (break=%b)" hdq_v2 hv2
           (show (List.init 8 (fun k -> (hv2 lsr k) land 1))) bok2)
    (hv2 = hdq_v2 && bok2);

  if !fails = 0 then
    Printf.printf "breadth4: 3 more hostile protocols (3-wire shared-data SPI with HiZ turnaround, 1-Wire overdrive with reset+presence, HDQ) generated from the one ISA + independently decoded. DHT22/SIRC/HX711/TM1637 from the D4 list are in breadth3; the device-READ half of each here is blocked on ROADMAP A3 (input appointments).\n"
  else (Printf.eprintf "breadth4: %d FAILED\n" !fails; exit 1)
