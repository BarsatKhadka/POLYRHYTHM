(* spi_target_test.ml -- C2 remaining: SPI TARGET (slave) role + multiple CS.

   Two clauses close the SPI feature set at the emulator level, built from the
   frozen appointment-ISA and checked by independent master-side oracles.

   (a) SPI TARGET / slave, full duplex.  An EXTERNAL master supplies the clock:
       the chip follows SCK with WAITPIN (rising then falling edge per bit), SAMPLEs
       MOSI at the rising edge (the A3 input appointment), and presents a response
       byte on MISO (one bit per clock, changed while SCK is low so it is stable at
       the sampling edge) -- SPI mode 0, MSB-first.  BOTH directions are checked:
         - MOSI (master -> chip): the chip's own RX capture stream must equal the
           byte the master drove, AND an independent decoder of the master's MOSI
           line agrees.
         - MISO (chip -> master): an independent master-side oracle samples the
           emitted MISO waveform at each SCK rising edge and must recover the chip's
           response byte.
       So the slave round-trip is pinned in both directions, by the chip's RX path
       and by an outside master oracle.

   (b) Multiple chip-selects.  A controller firmware drives N CS lines, asserts
       exactly ONE (active-low) and clocks a byte out on MOSI/SCK.  A per-target
       oracle decides a target "responds" iff its CS was asserted throughout the
       clocking; we assert that ONLY the selected target responds and that it
       recovers the transmitted byte, for every selection and over a fuzz.

   Honesty boundary: emulator model on the frozen verbs. The target follows the
   external clock with WAITPIN (the same stall primitive the RTL sequencer already
   implements) and captures via the A3 SAMPLE path (RTL RX-FIFO, A4) -- both port
   to hardware. MISO is driven as ordinary scheduled SET edges. Modes 1-3 are a
   phase/polarity change of the same structure; mode 0 is exercised here. *)

open Isa

let fails = ref 0
let check name c = Printf.printf "  [%s] %s\n" (if c then "PASS" else "FAIL") name; if not c then incr fails

(* ======================================================================= *)
(* (a) SPI TARGET / slave, full duplex (mode 0, MSB-first)                 *)
(* ======================================================================= *)
let sck = 5 and mosi = 4 and miso = 6
let pp = 20                              (* external master clock period *)

(* EXTERNAL master stimulus: square-wave SCK (high in 2nd half of each period),
   MOSI = byte MSB-first, bit k valid during window k. Idle after 8 bits. *)
let master_stim byte pin t =
  if pin = sck then (t >= 0 && (t mod pp) >= pp / 2)
  else if pin = mosi then (let k = t / pp in k < 8 && ((byte lsr (7 - k)) land 1) = 1)
  else true

(* TARGET firmware: per bit -- present MISO (response bit, MSB-first) while SCK is
   low, WAITPIN the rising edge, SAMPLE MOSI, WAITPIN the falling edge. LOAD 0 keeps
   the SAMPLE a zero-advance capture (the timeline is driven by the external SCK). *)
let spi_target_fw resp =
  Array.of_list
    (List.concat
       (List.init 8 (fun i ->
            let b = (resp lsr (7 - i)) land 1 in
            [ set ~pin:miso ~delay:0 (if b = 1 then High else Low)  (* drive MISO while SCK low *)
            ; waitpin ~pin:sck ~level:1                             (* rising edge *)
            ; load 0; sample ~mask:(1 lsl mosi) ()                  (* capture MOSI *)
            ; waitpin ~pin:sck ~level:0 ])))                        (* falling edge *)

(* independent master-side oracle: sample MISO (chip output) at each rising edge *)
let miso_decode events =
  let bit k =
    let t = k * pp + pp / 2 in                 (* SCK rising instant for window k *)
    if Emu.is_high (Emu.level_at events ~idle:Emu.L0 ~pin:miso ~t) then 1 else 0
  in
  List.fold_left (fun acc k -> acc lor (bit k lsl (7 - k))) 0 (List.init 8 Fun.id)

(* independent decoder of the master's own MOSI line (cross-check of the input) *)
let mosi_line_decode stim =
  let bit k = if stim mosi (k * pp + pp / 2) then 1 else 0 in
  List.fold_left (fun acc k -> acc lor (bit k lsl (7 - k))) 0 (List.init 8 Fun.id)

(* reconstruct the byte the chip recognised from its SAMPLE capture stream *)
let chip_recognised captures =
  List.filter (fun (tag, _) -> tag = 1) captures
  |> List.mapi (fun k (_, v) -> ((v lsr mosi) land 1) lsl (7 - k))   (* MSB-first *)
  |> List.fold_left ( lor ) 0

let run_target ~m ~r =
  let stim = master_stim m in
  let res = Emu.run ~input:stim (spi_target_fw r) in
  let mosi_in_oracle = mosi_line_decode stim in
  let mosi_chip = chip_recognised res.Emu.captures in
  let miso_out = miso_decode res.Emu.events in
  (mosi_in_oracle, mosi_chip, miso_out)

(* ======================================================================= *)
(* (b) Multiple chip-selects                                               *)
(* ======================================================================= *)
let ncs = 4
let cs i = 8 + i          (* CS lines on pins 8..11 *)
let m_mosi = 4 and m_sck = 5
let hp = 8                (* controller half-bit period *)

(* controller firmware: deselect all CS (high), assert CS[sel] (low) with setup,
   clock [byte] out MSB-first on MOSI (mode 0), then deselect. *)
let multi_cs_fw ~sel byte =
  let deselect_all = List.init ncs (fun i -> set ~pin:(cs i) ~delay:0 High) in
  let select = [ set ~pin:(cs sel) ~delay:hp Low ] in           (* assert + setup time *)
  let xfer =
    List.concat
      (List.init 8 (fun i ->
           let b = (byte lsr (7 - i)) land 1 in
           [ set ~pin:m_mosi ~delay:0 (if b = 1 then High else Low)
           ; set ~pin:m_sck ~delay:hp High
           ; set ~pin:m_sck ~delay:hp Low ]))
  in
  let deselect = [ set ~pin:(cs sel) ~delay:hp High ] in
  Array.of_list (deselect_all @ select @ xfer @ deselect)

(* per-target oracle: SCK rising-edge times from the emitted waveform *)
let sck_rising events =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = m_sck) events in
  let acc = ref [] and prev = ref Emu.L0 in
  List.iter (fun (e : Emu.event) ->
      if (not (Emu.is_high !prev)) && Emu.is_high e.v then acc := e.Emu.t :: !acc; prev := e.Emu.v) evs;
  List.rev !acc

(* a target responds iff its CS is low at EVERY clocking edge; if so it decodes
   MOSI MSB-first at those edges. Returns (responded, decoded_byte). *)
let target_view events ~tgt =
  let edges = sck_rising events in
  let cs_pin = cs tgt in
  let selected =
    List.for_all (fun t -> not (Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:cs_pin ~t))) edges
    && edges <> []
  in
  if not selected then (false, -1)
  else
    let v =
      List.fold_left (fun (acc, k) t ->
          let b = if Emu.is_high (Emu.level_at events ~idle:Emu.L0 ~pin:m_mosi ~t) then 1 else 0 in
          (acc lor (b lsl (7 - k)), k + 1)) (0, 0) edges |> fst
    in
    (true, v)

(* ======================================================================= *)
let () =
  Random.init 0x5A7;
  Printf.printf "=== SPI target role + multiple chip-selects (C2 remaining) ===\n";

  (* ---------- (a) target full-duplex: fixed vectors ---------- *)
  Printf.printf "\n-- (a) SPI target / slave (external clock, WAITPIN+SAMPLE, MISO response) --\n";
  let vectors = [ (0x00, 0xFF); (0xFF, 0x00); (0xA5, 0x5A); (0x3C, 0xC3); (0x81, 0x42); (0x01, 0x80) ] in
  let vec_ok = ref true in
  List.iter (fun (m, r) ->
      let mi, mc, mo = run_target ~m ~r in
      let ok = mi = m && mc = m && mo = r in
      Printf.printf "    MOSI=0x%02X MISO=0x%02X : master-oracle MOSI=0x%02X chip-recognised=0x%02X MISO-out=0x%02X %s\n"
        m r mi mc mo (if ok then "ok" else "BAD");
      if not ok then vec_ok := false)
    vectors;
  check "target full-duplex: chip recognises MOSI AND master oracle recovers MISO (both directions)" !vec_ok;

  (* ---------- (a) target full-duplex: fuzz both directions ---------- *)
  let fuzz_n = 3000 in
  let fok = ref 0 in
  for _ = 1 to fuzz_n do
    let m = Random.int 256 and r = Random.int 256 in
    let mi, mc, mo = run_target ~m ~r in
    if mi = m && mc = m && mo = r then incr fok
  done;
  check (Printf.sprintf "target fuzz: %d/%d (random MOSI x MISO) round-trip both directions" !fok fuzz_n)
    (!fok = fuzz_n);

  (* ---------- (b) multiple CS: selectivity ---------- *)
  Printf.printf "\n-- (b) multiple chip-selects (one of %d targets responds) --\n" ncs;
  let byte = 0xB4 in
  let sel_ok = ref true in
  for sel = 0 to ncs - 1 do
    let events = (Emu.run (multi_cs_fw ~sel byte)).Emu.events in
    let views = List.init ncs (fun t -> target_view events ~tgt:t) in
    let responders = List.filteri (fun _ (r, _) -> r) views |> List.length in
    let selected_byte = snd (List.nth views sel) in
    let others_silent =
      List.for_all (fun t -> t = sel || not (fst (List.nth views t))) (List.init ncs Fun.id)
    in
    let ok = responders = 1 && fst (List.nth views sel) && selected_byte = byte && others_silent in
    Printf.printf "    select CS%d : responders=%d  selected-target byte=0x%02X  others silent=%b  %s\n"
      sel responders selected_byte others_silent (if ok then "ok" else "BAD");
    if not ok then sel_ok := false
  done;
  check "multiple CS: exactly the selected target responds and recovers the byte; others silent" !sel_ok;

  (* ---------- (b) multiple CS: fuzz select x byte ---------- *)
  let cs_fuzz = 2000 in
  let cok = ref 0 in
  for _ = 1 to cs_fuzz do
    let sel = Random.int ncs and b = Random.int 256 in
    let events = (Emu.run (multi_cs_fw ~sel b)).Emu.events in
    let views = List.init ncs (fun t -> target_view events ~tgt:t) in
    let responders = List.filteri (fun _ (r, _) -> r) views |> List.length in
    let ok = responders = 1 && (match List.nth views sel with (true, v) -> v = b | _ -> false) in
    if ok then incr cok
  done;
  check (Printf.sprintf "multiple CS fuzz: %d/%d (random select x byte) -- only selected responds, byte correct"
           !cok cs_fuzz) (!cok = cs_fuzz);

  Printf.printf "\n";
  if !fails = 0 then
    Printf.printf
      "spi_target: C2 target+multiCS complete -- the chip acts as an SPI slave clocked by an external master \
       (WAITPIN on SCK, SAMPLE MOSI, MISO response), verified in BOTH directions by the chip's RX path and an \
       independent master oracle over %d+ transfers; and a multi-CS controller selects one of %d targets with \
       only that target responding, over %d+ selections.\n"
      (fuzz_n + List.length vectors) ncs (cs_fuzz + ncs)
  else (Printf.eprintf "spi_target: %d FAILED\n" !fails; exit 1)
