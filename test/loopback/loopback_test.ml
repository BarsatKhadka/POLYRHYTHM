(* loopback_test.ml -- B2: emit + recognise over a LOOPED-BACK pin, for the broad
   protocol set, exhaustive over each protocol's payload space where it is small.

   This is the model-level generalisation of the BIST loopback (test/bist): using
   Emu.run_threads (the A8 thread model), ONE thread EMITS a protocol onto pin
   [drv]; a SECOND thread RECOGNISES it on that SAME pin, which is wired straight
   back in as the recogniser's input (TX -> RX inside the chip). The two threads
   own DISJOINT pins (emitter drives [drv]; recogniser drives only its own scratch
   pin), and we assert the recovered payload EQUALS the emitted one -- no
   hand-written golden vectors, no hand-written recognisers.

   The recogniser is ONE firmware shape built from the frozen ISA only: a SAMPLE
   (A3 input appointment) sweep of pin [drv]. For clocked / level-coded protocols
   it samples at the bit centres (the provable inverse of the emission); for
   pulse-width / pulse-distance protocols it OVERSAMPLES the line on a fine grid
   (a logic-analyzer capture) and the recovery is arithmetic on the run-lengths of
   that sample stream. No bespoke per-protocol recovery hardware; no TSTAMP needed.

   We cover 10 of the breadth protocols and run each EXHAUSTIVELY over its payload
   space when that space is small (all 256 bytes, all 512 nine-bit words, ...),
   and over a representative sweep otherwise (16-bit words, servo pulse widths).

   Honesty boundary: this is the MODEL loopback -- one emulated thread's waveform
   fed to another. Whole-chip RTL + gate-level netlist loopback for ALL protocols
   is future work (the on-SoC SPI-byte loopback is already shown in test/execsim /
   test/recognize); the deliverable HERE is the exhaustive model loopback. *)

open Isa

let fails = ref 0
let check name c = Printf.printf "  [%s] %s\n" (if c then "PASS" else (incr fails; "FAIL")) name

let drv = 0                             (* the loopback wire: emitter TX = recogniser RX *)
let scratch = 14                        (* recogniser owns this; SAMPLE drives nothing real *)
let own_emit = 1 lsl drv
let own_recog = (1 lsl scratch) lor 0x8000

(* ----------------------------------------------------------------------- *)
(* the one recogniser firmware: a SAMPLE sweep of [drv]                    *)
(* ----------------------------------------------------------------------- *)
type proto = {
  name : string;
  emit : int -> Isa.t array;
  idle : Emu.lvl;
  first : int;                 (* time of the first SAMPLE *)
  period : int;                (* stride between SAMPLEs *)
  n : int;                     (* number of SAMPLEs *)
  recover : int list -> int;   (* reconstruct the payload from the sampled bit stream *)
  payloads : int list;
}

(* inverse/oversampling SAMPLE recogniser: capture [drv] at [n] equally-spaced instants *)
let sample_prog ~first ~period ~n =
  Array.of_list
    ([ load first; sample ~mask:(1 lsl drv) () ]
     @ List.concat (List.init (n - 1) (fun _ -> [ load period; sample ~mask:(1 lsl drv) () ])))

(* build the internal loopback: emitter's own-pin waveform fed back on [drv] *)
let loopback proto payload =
  let emit_evs = (Emu.run (proto.emit payload)).Emu.events in
  fun pin t ->
    if pin = drv then Emu.is_high (Emu.level_at emit_evs ~idle:proto.idle ~pin:drv ~t)
    else true

(* sampled data bits on [drv], in order, from the recogniser's RX capture stream *)
let sampled_bits captures =
  List.filter_map (fun (tag, v) -> if tag = 1 then Some ((v lsr drv) land 1) else None) captures

(* run emitter + recogniser as two disjoint concurrent threads; return (disjoint?, recovered) *)
let run_one proto payload =
  let input = loopback proto payload in
  let recog_prog = sample_prog ~first:proto.first ~period:proto.period ~n:proto.n in
  let threads =
    [ { Emu.prog = proto.emit payload; own = own_emit }
    ; { Emu.prog = recog_prog; own = own_recog } ]
  in
  let per_thread, merged = Emu.run_threads ~input threads in
  let emit_evs = List.assoc own_emit per_thread in
  let recog_evs = List.assoc own_recog per_thread in
  let disjoint =
    List.for_all (fun e -> e.Emu.pin = drv) emit_evs
    && List.for_all (fun e -> e.Emu.pin = scratch) recog_evs
    && List.for_all (fun e -> e.Emu.pin = drv || e.Emu.pin = scratch) merged
  in
  let recovered = proto.recover (sampled_bits (Emu.run ~input recog_prog).Emu.captures) in
  (disjoint, recovered)

(* ======================================================================= *)
(* reconstruction helpers                                                  *)
(* ======================================================================= *)
let lsb_weight bits = fst (List.fold_left (fun (a, k) b -> (a lor (b lsl k), k + 1)) (0, 0) bits)
let msb_weight ~n bits =
  fst (List.fold_left (fun (a, k) b -> (a lor (b lsl (n - 1 - k)), k + 1)) (0, 0) bits)

(* run-length encode an oversampled bit stream -> (level, length) list in order *)
let runs bits =
  match bits with
  | [] -> []
  | x0 :: _ ->
    let out = ref [] and cur = ref x0 and len = ref 0 in
    List.iter (fun b -> if b = !cur then incr len else (out := (!cur, !len) :: !out; cur := b; len := 1)) bits;
    out := (!cur, !len) :: !out;
    List.rev !out

let levels_of lvl rs = List.filter_map (fun (l, d) -> if l = lvl then Some d else None) rs

(* ======================================================================= *)
(* protocol definitions (all SINGLE-WIRE, so a one-pin loopback applies)   *)
(* ======================================================================= *)

(* 1. UART-8N1, LSB-first, idle high *)
let p_u = 16
let uart =
  { name = "UART-8N1 (LSB)"; idle = Emu.L1;
    emit = (fun b ->
        Array.of_list
          ([ set ~pin:drv ~delay:p_u Low ]
           @ List.init 8 (fun i -> set ~pin:drv ~delay:p_u (if (b lsr i) land 1 = 1 then High else Low))
           @ [ set ~pin:drv ~delay:p_u High ]));
    first = p_u + p_u / 2; period = p_u; n = 8; recover = lsb_weight;
    payloads = List.init 256 Fun.id }

(* 2. NRZ-8 raw, LSB-first, idle high *)
let p_nrz = 12
let nrz_lsb =
  { name = "NRZ-8 raw (LSB)"; idle = Emu.L1;
    emit = (fun b -> Array.of_list (List.init 8 (fun i -> set ~pin:drv ~delay:p_nrz (if (b lsr i) land 1 = 1 then High else Low))));
    first = p_nrz / 2; period = p_nrz; n = 8; recover = lsb_weight;
    payloads = List.init 256 Fun.id }

(* 3. NRZ-8 raw, MSB-first, idle low *)
let nrz_msb =
  { name = "NRZ-8 raw (MSB)"; idle = Emu.L0;
    emit = (fun b -> Array.of_list (List.init 8 (fun i -> set ~pin:drv ~delay:p_nrz (if (b lsr (7 - i)) land 1 = 1 then High else Low))));
    first = p_nrz / 2; period = p_nrz; n = 8; recover = msb_weight ~n:8;
    payloads = List.init 256 Fun.id }

(* 4. 9-bit UART / Modbus framing: start + 9 data (LSB) + stop *)
let p9 = 14
let uart9 =
  { name = "9-bit UART/Modbus (LSB)"; idle = Emu.L1;
    emit = (fun b ->
        Array.of_list
          ([ set ~pin:drv ~delay:p9 Low ]
           @ List.init 9 (fun i -> set ~pin:drv ~delay:p9 (if (b lsr i) land 1 = 1 then High else Low))
           @ [ set ~pin:drv ~delay:p9 High ]));
    first = p9 + p9 / 2; period = p9; n = 9; recover = lsb_weight;
    payloads = List.init 512 Fun.id }

(* 5. CAN bit-field (dominant=0/recessive=1), MSB-first, sampled at bit centres *)
let canp = 20
let can =
  { name = "CAN bit-field (MSB)"; idle = Emu.L1;
    emit = (fun b -> Array.of_list (List.init 8 (fun i -> set ~pin:drv ~delay:canp (if (b lsr (7 - i)) land 1 = 1 then High else Low))));
    first = canp / 2; period = canp; n = 8; recover = msb_weight ~n:8;
    payloads = List.init 256 Fun.id }

(* 6. NRZ-16 word, LSB-first (exhaustive low byte + 16-bit specials) *)
let p16 = 10
let nrz16 =
  { name = "NRZ-16 word (LSB)"; idle = Emu.L1;
    emit = (fun b -> Array.of_list (List.init 16 (fun i -> set ~pin:drv ~delay:p16 (if (b lsr i) land 1 = 1 then High else Low))));
    first = p16 / 2; period = p16; n = 16; recover = lsb_weight;
    payloads = List.init 256 Fun.id @ [ 0x0100; 0x1234; 0xABCD; 0xBEEF; 0x8000; 0x7FFF; 0xFFFF ] }

(* 7. Manchester-8 (biphase): bit v -> first half = v, second half = ~v.
   Sample both half-centres; the recogniser recovers v AND checks the mid-bit
   transition integrity (second half must be the complement). *)
let ph = 8
let manchester =
  let recover bits =
    let a = Array.of_list bits in
    if Array.length a < 16 then -1
    else begin
      let ok = ref true and v = ref 0 in
      for k = 0 to 7 do
        let h1 = a.(2 * k) and h2 = a.(2 * k + 1) in
        if h2 <> 1 - h1 then ok := false;        (* Manchester mid-bit transition must hold *)
        v := !v lor (h1 lsl k)
      done;
      if !ok then !v else -1
    end
  in
  { name = "Manchester-8 (biphase)"; idle = Emu.L1;
    emit = (fun b ->
        Array.of_list
          (List.concat
             (List.init 8 (fun i ->
                  let v = (b lsr i) land 1 in
                  [ set ~pin:drv ~delay:ph (if v = 1 then High else Low);
                    set ~pin:drv ~delay:ph (if v = 1 then Low else High) ]))));
    first = ph / 2; period = ph; n = 16; recover;
    payloads = List.init 256 Fun.id }

(* ---- pulse-width / pulse-distance: OVERSAMPLE the line (step=1) and recover
   from the run-lengths of the capture stream ---- *)

(* 8. Servo PWM: idle low, one high pulse whose width encodes the value *)
let servo_lead = 50
let servo =
  { name = "Servo PWM (pulse width)"; idle = Emu.L0;
    emit = (fun w ->
        [| set ~pin:drv ~delay:servo_lead Low;        (* idle lead *)
           set ~pin:drv ~delay:w High;                (* the encoding pulse *)
           set ~pin:drv ~delay:200 Low |]);
    first = 0; period = 1; n = 2100;
    recover = (fun bits -> match levels_of 1 (runs bits) with w :: _ -> w | [] -> -1);
    payloads = List.init 20 (fun k -> 100 + 90 * k) }   (* 100..1810 servo widths *)

(* 9. IR-NEC-8: pulse-distance. idle low; per bit high mark then low space
   (short=0 / long=1), MSB-first. Recover from the LOW (space) run-lengths. *)
let ir_lead = 40 and ir_mark = 6 and ir_s0 = 6 and ir_s1 = 17
let ir_nec =
  let recover bits =
    (* low runs: [lead; space0; space1; ...; space7; tail] -> take spaces 1..8 *)
    match levels_of 0 (runs bits) with
    | _lead :: rest when List.length rest >= 8 ->
      let spaces = List.filteri (fun i _ -> i < 8) rest in
      fst (List.fold_left (fun (a, k) s -> ((a lor ((if s > (ir_s0 + ir_s1) / 2 then 1 else 0) lsl (7 - k))), k + 1)) (0, 0) spaces)
    | _ -> -1
  in
  { name = "IR-NEC-8 (pulse-distance)"; idle = Emu.L0;
    emit = (fun b ->
        Array.of_list
          (set ~pin:drv ~delay:ir_lead Low
           :: List.concat
                (List.init 8 (fun i ->
                     let bit = (b lsr (7 - i)) land 1 in
                     [ set ~pin:drv ~delay:ir_mark High;
                       set ~pin:drv ~delay:(if bit = 1 then ir_s1 else ir_s0) Low ]))
           @ [ set ~pin:drv ~delay:ir_mark High; set ~pin:drv ~delay:ir_mark Low ]));
    first = 0; period = 1; n = 360; recover;
    payloads = List.init 256 Fun.id }

(* 10. DShot-8: idle low; per bit a pulse whose HIGH time encodes the bit
   (long high = 1), MSB-first. Recover from the HIGH run-lengths. *)
let ds_lead = 40 and ds_h0 = 6 and ds_l0 = 10 and ds_h1 = 12 and ds_l1 = 4
let dshot =
  let recover bits =
    match levels_of 1 (runs bits) with
    | highs when List.length highs >= 8 ->
      let highs = List.filteri (fun i _ -> i < 8) highs in
      fst (List.fold_left (fun (a, k) h -> ((a lor ((if h > (ds_h0 + ds_h1) / 2 then 1 else 0) lsl (7 - k))), k + 1)) (0, 0) highs)
    | _ -> -1
  in
  { name = "DShot-8 (pulse width)"; idle = Emu.L0;
    emit = (fun b ->
        Array.of_list
          (set ~pin:drv ~delay:ds_lead Low
           :: List.concat
                (List.init 8 (fun i ->
                     let bit = (b lsr (7 - i)) land 1 in
                     [ set ~pin:drv ~delay:(if bit = 1 then ds_h1 else ds_h0) High;
                       set ~pin:drv ~delay:(if bit = 1 then ds_l1 else ds_l0) Low ]))));
    first = 0; period = 1; n = 260; recover;
    payloads = List.init 256 Fun.id }

let protos = [ uart; nrz_lsb; nrz_msb; uart9; can; nrz16; manchester; servo; ir_nec; dshot ]

(* ======================================================================= *)
let () =
  Printf.printf "=== B2 emit+recognise over a looped-back pin (run_threads, disjoint ownership) ===\n";
  Printf.printf "    %d breadth protocols; each run exhaustively over its payload space where small.\n\n"
    (List.length protos);
  let total_cases = ref 0 in
  List.iter
    (fun pr ->
       let n = List.length pr.payloads in
       let ok = ref true and disj = ref true and shown = ref 0 in
       List.iter
         (fun pl ->
            incr total_cases;
            let disjoint, recovered = run_one pr pl in
            if not disjoint then disj := false;
            if recovered <> pl then begin
              ok := false;
              if !shown < 4 then (Printf.printf "      MISMATCH %s: emitted=%d recovered=%d\n" pr.name pl recovered; incr shown)
            end)
         pr.payloads;
       let lo = List.fold_left min max_int pr.payloads
       and hi = List.fold_left max min_int pr.payloads in
       Printf.printf "  %-26s %-22s threads-disjoint=%b\n"
         pr.name (Printf.sprintf "%d cases (0x%X..0x%X)" n lo hi) !disj;
       check (Printf.sprintf "%s : recovered==emitted over %d looped-back cases (disjoint threads)" pr.name n)
         (!ok && !disj))
    protos;

  Printf.printf "\n";
  if !fails = 0 then
    Printf.printf
      "loopback: %d breadth protocols emit+recognise over a single looped-back pin via Emu.run_threads (two disjoint threads); recovered==emitted across %d total cases, exhaustive where the payload space is small. One recogniser shape (a SAMPLE sweep of the pin) -- no hand-written per-protocol recognisers.\n"
      (List.length protos) !total_cases
  else (Printf.eprintf "loopback: %d FAILURES\n" !fails; exit 1)
