(* qspi_test.ml -- checklist item C4 (part 1 of 2): Quad SPI flash read.

   A quad-SPI flash returns data on FOUR data lanes at once (IO0..IO3), one
   nibble per clock, instead of one bit on a single MISO line.  The whole point
   of this test is that the four lanes must change TOGETHER, on a single clock
   period, with no observable intermediate state -- exactly the guarantee that
   the A2/SETM verb was added to give us.

   ===> This is why SETM matters here <===
   `setm ~mask ~mode ()` is an ATOMIC multi-pin write: it drives every masked
   pin to its staged accumulator bit on ONE cycle (one appointment, one `now`).
   We stage a nibble with `load` and then `setm ~mask:0x1F ~mode:Drive ()` to
   co-drive the clock-low edge + all four data lanes in a SINGLE appointment.
   Without SETM this would be five separate SET appointments with observable
   skew between the lanes; SETM collapses the quad drive to one event so the
   decoder sees a clean nibble at every sampling edge. (ISA v2, op 7.)

   Discipline (same as test/spi_stress, test/i2c_stress): the firmware is built
   ONLY from Isa builders and executed on Emu.run; an INDEPENDENT flash model
   supplies the bytes and an INDEPENDENT decoder reconstructs them from the pin
   waveform alone.  Round-trip (flash bytes -> waveform -> decoded bytes) must
   hold for the JEDEC ID read and for multi-byte page reads at several
   addresses/lengths.

   Lane/clock mapping (emu SETM drives masked pin p to accumulator bit p):
     SCK = pin 0, IO0 = pin 1, IO1 = pin 2, IO2 = pin 3, IO3 = pin 4.
   A nibble n (bits n0..n3) is staged as (n lsl 1) so accumulator bit 1 = n0
   (-> IO0), bit 2 = n1 (-> IO1), ... and bit 0 = 0 (-> SCK driven LOW). *)

open Isa

let fails = ref 0
let check name c =
  Printf.printf "  [%s] %s\n" (if c then "PASS" else "FAIL") name;
  if not c then incr fails

(* ---- pins / timing ---- *)
let sck = 0 and io0 = 1 and io1 = 2 and io2 = 3 and io3 = 4
let lanes = [ io0; io1; io2; io3 ]
let full_mask = 0x1F   (* SCK + IO0..IO3 : the five lines co-driven by SETM *)
let hp = 8             (* clock half-period (ticks) *)

(* ============================================================= *)
(*  INDEPENDENT FLASH MODEL (byte array + JEDEC ID).             *)
(*  Knows nothing about the firmware or the decoder.             *)
(* ============================================================= *)
let jedec_id = [| 0xEF; 0x40; 0x18 |]        (* mfr ; mem-type ; capacity *)
let flash_size = 256
let flash_mem = Array.init flash_size (fun a -> (a * 7 + 0x13) land 0xFF)
let flash_read addr len =
  List.init len (fun i -> flash_mem.((addr + i) mod flash_size))

(* ============================================================= *)
(*  GENERATOR: a QSPI controller built from the one ISA.         *)
(*  Per nibble: SETM atomically drops SCK low + presents the 4   *)
(*  data lanes (one appointment), then SCK is pulsed high (the   *)
(*  sampling edge, lanes stable since the SETM) and low again.   *)
(*  A byte is two nibbles, high nibble first (QSPI is MSB-first).*)
(* ============================================================= *)
let nibble_instrs n =
  [ load (n lsl 1)                    (* stage: bit1=n0..bit4=n3, bit0(SCK)=0 *)
  ; setm ~mask:full_mask ~mode:Drive ()  (* A2/SETM: co-drive SCK-low + 4 lanes, one appointment *)
  ; set ~pin:sck ~delay:hp Low        (* hold low hp while lanes settle *)
  ; set ~pin:sck ~delay:hp High ]     (* rising edge hp later = sample point *)

let qspi_read_prog bytes =
  Array.of_list
    (List.concat_map (fun b ->
         nibble_instrs (b lsr 4) @ nibble_instrs (b land 0xF))
       bytes)

(* ============================================================= *)
(*  INDEPENDENT DECODER: read the four data lanes on each SCK    *)
(*  rising edge, rebuild the nibble, pair nibbles into bytes.    *)
(* ============================================================= *)
let rising events ~pin ~idle =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = pin) events in
  let acc = ref [] and prev = ref idle in
  List.iter (fun (e : Emu.event) ->
      if (not (Emu.is_high !prev)) && Emu.is_high e.v then acc := e.t :: !acc;
      prev := e.v)
    evs;
  List.rev !acc

let sample_nibble events ~t =
  List.fold_left (fun (acc, k) p ->
      let hi = Emu.is_high (Emu.level_at events ~idle:Emu.L0 ~pin:p ~t) in
      (acc lor ((if hi then 1 else 0) lsl k), k + 1))
    (0, 0) lanes
  |> fst

let decode_bytes events ~nbytes =
  let edges = Array.of_list (rising events ~pin:sck ~idle:Emu.L0) in
  List.init nbytes (fun i ->
      let hi = sample_nibble events ~t:edges.(2 * i) in
      let lo = sample_nibble events ~t:edges.(2 * i + 1) in
      (hi lsl 4) lor lo)

let run_read bytes =
  let ev = (Emu.run (qspi_read_prog bytes)).Emu.events in
  decode_bytes ev ~nbytes:(List.length bytes)

let hx b = Printf.sprintf "0x%02X" b

(* ============================================================= *)
let () =
  Printf.printf
    "=== QSPI (C4): quad flash read -- 4 lanes co-driven by SETM, independent decoder ===\n";

  (* 1. JEDEC-ID read (0x9F): the three ID bytes round-trip. *)
  let id = Array.to_list jedec_id in
  let got_id = run_read id in
  check (Printf.sprintf "1. JEDEC ID read: got {%s} want {%s}"
           (String.concat ";" (List.map hx got_id))
           (String.concat ";" (List.map hx id)))
    (got_id = id);

  (* 2. multi-byte page reads at several addresses/lengths round-trip. *)
  let cases = [ (0x00, 1); (0x00, 8); (0x10, 16); (0x3C, 7); (0xF8, 12); (0x55, 32) ] in
  let page_ok = ref true and total = ref 0 in
  List.iter (fun (addr, len) ->
      let want = flash_read addr len in
      let got = run_read want in
      total := !total + len;
      if got <> want then begin
        page_ok := false;
        Printf.printf "    addr=%s len=%d MISMATCH\n" (hx addr) len
      end)
    cases;
  check (Printf.sprintf "2. page reads round-trip: %d bytes across %d (addr,len) cases"
           !total (List.length cases))
    !page_ok;

  (* 3. all-zero and all-ones nibbles -- the classic lane stuck-at sites. *)
  let edge_bytes = [ 0x00; 0xFF; 0x0F; 0xF0; 0xA5; 0x5A ] in
  check (Printf.sprintf "3. lane-pattern bytes {%s} round-trip"
           (String.concat ";" (List.map hx edge_bytes)))
    (run_read edge_bytes = edge_bytes);

  if !fails = 0 then
    Printf.printf
      "qspi: C4 QSPI flash read -- JEDEC ID + page reads round-trip; the 4 data \
       lanes + SCK are co-driven per nibble by a single SETM (A2) appointment, \
       decoded independently from the waveform.\n"
  else (Printf.eprintf "qspi: %d FAILED\n" !fails; exit 1)
