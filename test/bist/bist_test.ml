(* bist_test.ml -- B6: boot-time Built-In Self-Test as a pair of hardware threads
   over an INTERNAL LOOPBACK, using Emu.run_threads (the A8 thread model).

   One thread EMITS a protocol onto a pin; a second thread SAMPLEs/recognises that
   same pin. The two run concurrently on DISJOINT pin ownership (the emitter drives
   its pin; the recogniser drives nothing, it only listens). The loopback feeds the
   emitter's own-pin waveform back in as the recogniser's input -- a wire from TX to
   RX inside the chip.

   The recogniser is the PROVABLY-INVERSE of the emitter: the recovery formula is
   the exact inverse of the emission, so the BIST pass condition is simply
   recovered == emitted. No external golden vector is needed -- the chip checks
   itself. We run this for SIX protocols.

   Then we INJECT FAULTS (a stuck/flipped bit on the loopback wire, and a timing
   skew) and assert the BIST CATCHES them: recovered != emitted => fault flagged.

   Note on the model (docs/hardware_threads.md): Emu.run_threads models the spatial
   half of A8 (disjoint ownership, time-merged firing) and returns per-thread event
   streams. It runs each thread with Emu.run under the shared input, so the
   recogniser's RX captures are obtained by the identical Emu.run the thread model
   performs -- same program, same loopback input, same result. *)

open Isa

let fails = ref 0
let check name c = Printf.printf "  [%s] %s\n" (if c then "PASS" else (incr fails; "FAIL")) name

let drv = 0                 (* the loopback wire (emitter TX = recogniser RX) *)
let own_emit = 1 lsl drv    (* emitter owns the driven pin *)
let own_recog = 0x8000      (* recogniser owns a disjoint pin (drives nothing) *)

type order = Lsb_first | Msb_first

type proto = {
  name : string;
  nbits : int;
  period : int;
  start_bit : bool;         (* UART-style framing? *)
  order : order;
  idle : Emu.lvl;
  payload : int;
}

(* ---- emitter firmware: drive [drv] with the framed payload ---- *)
let emitter pr =
  let bit_at i =
    match pr.order with
    | Lsb_first -> (pr.payload lsr i) land 1
    | Msb_first -> (pr.payload lsr (pr.nbits - 1 - i)) land 1
  in
  let data =
    List.init pr.nbits (fun i ->
        set ~pin:drv ~delay:pr.period (if bit_at i = 1 then High else Low))
  in
  let frame =
    (if pr.start_bit then [ set ~pin:drv ~delay:pr.period Low ] else [])
    @ data
    @ (if pr.start_bit then [ set ~pin:drv ~delay:pr.period High ] else [])
  in
  Array.of_list frame

(* ---- recogniser firmware: SAMPLE [drv] at the data-bit centres ---- *)
let first_centre pr = (if pr.start_bit then pr.period else 0) + pr.period / 2
let recogniser pr =
  Array.of_list
    ([ load (first_centre pr); sample ~mask:(1 lsl drv) () ]
     @ List.concat
         (List.init (pr.nbits - 1) (fun _ -> [ load pr.period; sample ~mask:(1 lsl drv) () ])))

(* provably-inverse reconstruction: bit received at step k -> its payload weight *)
let recover pr captures =
  let bits =
    List.filter_map (fun (tag, v) -> if tag = 1 then Some ((v lsr drv) land 1) else None) captures
  in
  List.fold_left
    (fun (acc, k) b ->
       let w = match pr.order with Lsb_first -> k | Msb_first -> pr.nbits - 1 - k in
       (acc lor (b lsl w), k + 1))
    (0, 0) bits
  |> fst

(* build the internal loopback input from the emitter's own-pin waveform *)
let loopback pr =
  let emit_evs = (Emu.run (emitter pr)).Emu.events in
  fun pin t ->
    if pin = drv then Emu.is_high (Emu.level_at emit_evs ~idle:pr.idle ~pin:drv ~t)
    else true

(* run emitter+recogniser as two concurrent threads over the loopback, and recover *)
let bist_run pr ~input =
  let threads =
    [ { Emu.prog = emitter pr; own = own_emit }
    ; { Emu.prog = recogniser pr; own = own_recog } ]
  in
  let per_thread, merged = Emu.run_threads ~input threads in
  (* the recogniser's RX captures: the same Emu.run the thread model performed *)
  let captures = (Emu.run ~input (recogniser pr)).Emu.captures in
  (per_thread, merged, recover pr captures)

let protos = [
  { name = "UART-8N1 LSB-first  P=16"; nbits = 8;  period = 16; start_bit = true;  order = Lsb_first; idle = Emu.L1; payload = 0xA5 };
  { name = "UART-8N1 LSB-first  P=20"; nbits = 8;  period = 20; start_bit = true;  order = Lsb_first; idle = Emu.L1; payload = 0x3C };
  { name = "NRZ raw   LSB-first P=12"; nbits = 8;  period = 12; start_bit = false; order = Lsb_first; idle = Emu.L1; payload = 0xF0 };
  { name = "NRZ raw   MSB-first P=14"; nbits = 8;  period = 14; start_bit = false; order = Msb_first; idle = Emu.L1; payload = 0x99 };
  { name = "16-bit wd LSB-first P=10"; nbits = 16; period = 10; start_bit = false; order = Lsb_first; idle = Emu.L1; payload = 0xBEEF };
  { name = "SPI-ish   MSB-first P=18"; nbits = 8;  period = 18; start_bit = false; order = Msb_first; idle = Emu.L0; payload = 0x6D };
]

let () =
  Printf.printf "=== B6 boot BIST: emitter thread + inverse-recogniser thread over internal loopback ===\n";
  Printf.printf "\n-- %d protocols: pass == recovered equals emitted (self-checking) --\n" (List.length protos);
  List.iter
    (fun pr ->
       let input = loopback pr in
       let per_thread, merged, recovered = bist_run pr ~input in
       (* concurrency / disjointness evidence from run_threads *)
       let emit_evs = List.assoc own_emit per_thread in
       let recog_evs = List.assoc own_recog per_thread in
       let disjoint =
         List.for_all (fun e -> e.Emu.pin = drv) merged
         && recog_evs = []                         (* listener drives nothing *)
         && List.for_all (fun e -> e.Emu.pin = drv) emit_evs
       in
       Printf.printf "    %-26s emitted=0x%0*X recovered=0x%0*X  [threads disjoint:%b]\n"
         pr.name ((pr.nbits + 3) / 4) pr.payload ((pr.nbits + 3) / 4) recovered disjoint;
       check (Printf.sprintf "BIST %s : recovered==emitted (inverse holds)" pr.name)
         (recovered = pr.payload && disjoint))
    protos;

  Printf.printf "\n-- fault injection: BIST must FLAG a corrupted loopback --\n";
  let pr = List.hd protos in
  let good = loopback pr in

  (* fault A: flip the wire during data-bit 3's window (a stuck/crossed bit) *)
  let fault_lo = (if pr.start_bit then pr.period else 0) + 3 * pr.period in
  let fault_hi = fault_lo + pr.period in
  let faulted_bit pin t =
    let v = good pin t in
    if pin = drv && t >= fault_lo && t < fault_hi then not v else v
  in
  let _, _, rec_bit = bist_run pr ~input:faulted_bit in
  Printf.printf "    bit-flip fault on data bit 3 : emitted=0x%02X recovered=0x%02X\n" pr.payload rec_bit;
  check "BIST catches a flipped loopback bit (recovered != emitted => fault flagged)"
    (rec_bit <> pr.payload);

  (* fault B: timing skew -- shift the whole waveform so sampling misaligns *)
  let skew = pr.period / 2 + 2 in
  let faulted_time pin t = good pin (t - skew) in
  let _, _, rec_time = bist_run pr ~input:faulted_time in
  Printf.printf "    timing-skew fault (%d ticks) : emitted=0x%02X recovered=0x%02X\n" skew pr.payload rec_time;
  check "BIST catches a timing skew (recovered != emitted => fault flagged)"
    (rec_time <> pr.payload);

  Printf.printf "\n";
  if !fails = 0 then
    Printf.printf
      "bist: %d protocols self-check via an inverse recogniser over internal loopback (run_threads, disjoint ownership); injected bit-flip and timing-skew faults are both flagged.\n"
      (List.length protos)
  else (Printf.eprintf "bist: %d FAILURES\n" !fails; exit 1)
