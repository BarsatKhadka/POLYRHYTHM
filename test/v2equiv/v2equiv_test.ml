(* v2equiv_test.ml -- E5: v2 instruction equivalence.

   v1 was proven equivalent across the shared single-source code (test/cosim):
   the decoder functor instantiated at Bits == Isa.decode, over the real program
   words plus 20000 random words. But cosim's random sweep only built opcodes
   0..6 -- it NEVER exercised SETM (opcode 7). The v2 additions (A2/A3) are the
   SETM family:
     - OUTPUT  (setm ~mask ~mode ~chain)   atomic multi-pin write
     - SAMPLE  (sample ~mask)              timed input capture
     - TSTAMP  (tstamp ~pin ~edge)         edge timestamp
   This test gives them the same treatment, and more: for every v2 word it
   checks the full chain

     builder -> encode -> decode -> {setm_kind, drive_mode, mask/pin, edge,
                                     chain, to_string}

   round-trips to exactly what the builder put in, AND that the Hardcaml decoder
   functor (Decoder.B, instantiated at Bits -- the same code emitted as RTL)
   extracts the identical raw fields. The field sweep is EXHAUSTIVE over the
   encodable operand space (all 2^16 masks) for OUTPUT/SAMPLE, exhaustive over
   pin x edge for TSTAMP, plus a 20000-word random raw-word sweep over the whole
   opcode-7 space to stress the decoder functor the way cosim stressed op 0..6.

   Assert 0 mismatches. *)

open Hardcaml

let fails = ref 0
let checks = ref 0
let check name cond =
  incr checks;
  if not cond then (Printf.eprintf "FAIL: %s\n" name; incr fails)

(* raw fields via the Hardcaml decoder functor at Bits (== the RTL decoder). *)
let rtl_fields w =
  let f = Decoder.B.decode (Bits.of_int ~width:32 w) in
  ( Bits.to_int f.opcode, Bits.to_int f.pin, Bits.to_int f.flags, Bits.to_int f.operand )

(* the decoder functor (Bits) must agree with Isa.decode on word [w]. *)
let functor_agrees w =
  let (o, p, fl, op) = rtl_fields w in
  let d = Isa.decode w in
  (o = Isa.opcode_to_int d.op) && (p = d.pin) && (fl = d.flags) && (op = d.operand)

(* the shared encode/decode must round-trip instruction [i] exactly. *)
let roundtrips (i : Isa.t) = Isa.decode (Isa.encode i) = i

(* to_string must be stable across the encode/decode boundary (and never raise). *)
let to_string_stable (i : Isa.t) =
  let s = Isa.to_string i in
  String.length s > 0 && s = Isa.to_string (Isa.decode (Isa.encode i))

(* one combined assertion for a v2 word built by a builder, with the fields the
   builder is known to have put in. [expect] names what decode must recover. *)
let words = ref 0
let verify_builder ~label (i : Isa.t) ~kind ~pin ~operand ~extra =
  incr words;
  let d = Isa.decode (Isa.encode i) in
  check (label ^ ": encode/decode round-trips") (roundtrips i);
  check (label ^ ": decoder functor (Bits) == Isa.decode") (functor_agrees (Isa.encode i));
  check (label ^ ": decodes to SETM opcode") (d.op = Isa.SETM);
  check (label ^ ": setm_kind") (Isa.setm_kind d = kind);
  check (label ^ ": pin field") (d.pin = pin);
  check (label ^ ": operand/mask field") (d.operand = operand);
  check (label ^ ": to_string stable") (to_string_stable i);
  extra d

let () =
  Printf.printf
    "=== E5: v2 (SETM family) instruction equivalence -- single source == builders == RTL functor ===\n";

  (* ---- OUTPUT: setm ~mask ~mode ~chain : exhaustive over all 2^16 masks x
     {Drive,Release} x {chain,no-chain}. drive_mode and chain must decode back. *)
  let modes = [ Isa.Drive; Isa.Release ] in
  List.iter (fun mode ->
    List.iter (fun chain ->
      for mask = 0 to 0xFFFF do
        let i = Isa.setm ~chain ~mask ~mode () in
        verify_builder
          ~label:(Printf.sprintf "OUTPUT mask=0x%04X %s chain=%b" mask
                    (Isa.drive_mode_to_string mode) chain)
          i ~kind:Isa.Output ~pin:0 ~operand:mask
          ~extra:(fun d ->
            check "OUTPUT: drive_mode decodes to builder's mode"
              (Isa.drive_mode_of_int (d.flags land 0b11) = mode);
            check "OUTPUT: chain bit decodes to builder's chain"
              (Isa.chain d = chain))
      done)
      [ false; true ])
    modes;

  (* ---- SAMPLE: sample ~mask : exhaustive over all 2^16 masks. ---- *)
  for mask = 0 to 0xFFFF do
    let i = Isa.sample ~mask () in
    verify_builder
      ~label:(Printf.sprintf "SAMPLE mask=0x%04X" mask)
      i ~kind:Isa.Sample ~pin:0 ~operand:mask
      ~extra:(fun _ -> ())
  done;

  (* ---- TSTAMP: tstamp ~pin ~edge : exhaustive over pin 0..15 x {Rising,Falling}.
     The builder encodes the watched pin ONE-HOT in operand and the edge in
     flags[0]; decode must recover both. ---- *)
  List.iter (fun edge ->
    for pin = 0 to 15 do
      let i = Isa.tstamp ~pin ~edge () in
      let expect_operand = (1 lsl pin) land 0xFFFF in
      verify_builder
        ~label:(Printf.sprintf "TSTAMP pin=%d %s" pin
                  (match edge with Isa.Rising -> "rising" | Isa.Falling -> "falling"))
        i ~kind:Isa.Tstamp ~pin:0 ~operand:expect_operand
        ~extra:(fun d ->
          let rising_bit = d.flags land 1 in
          let want = match edge with Isa.Rising -> 1 | Isa.Falling -> 0 in
          check "TSTAMP: edge bit decodes to builder's edge" (rising_bit = want);
          check "TSTAMP: watched pin is one-hot in operand"
            (d.operand = (1 lsl pin)))
    done)
    [ Isa.Rising; Isa.Falling ];

  (* ---- raw-word sweep over the whole opcode-7 space: the v2 analogue of
     cosim's 20000-word check (which only reached op 0..6). Every SETM-opcode
     word -- including reserved kind 3 and reserved mode bits -- must decode the
     same way through Isa.decode and the RTL decoder functor, and must survive
     encode(decode(w)) with its fields preserved (the fields decode fixes). ---- *)
  let seed = ref 0x2468ACE in
  let rnd () = seed := (!seed * 1103515245 + 12345) land 0x3FFFFFFF; !seed in
  let random_words = 20000 in
  for _ = 1 to random_words do
    let w =
      (7 lsl Isa.op_lo)                              (* opcode = SETM *)
      lor ((rnd () land 0xF) lsl Isa.pin_lo)
      lor ((rnd () land 0xFF) lsl Isa.flags_lo)
      lor (rnd () land 0xFFFF)
    in
    check (Printf.sprintf "raw 0x%08X: functor (Bits) == Isa.decode" w)
      (functor_agrees w);
    let d = Isa.decode w in
    (* fields survive a re-encode of the decoded record *)
    check (Printf.sprintf "raw 0x%08X: decode/encode field-stable" w)
      (Isa.encode d = w);
    (* to_string never raises on any op-7 word (incl. reserved kind 3) *)
    check (Printf.sprintf "raw 0x%08X: to_string total" w)
      (String.length (Isa.to_string d) > 0)
  done;

  let output_words = 0x10000 * 2 * 2 in
  let sample_words = 0x10000 in
  let tstamp_words = 16 * 2 in
  Printf.printf
    "v2equiv: builder sweep = %d OUTPUT + %d SAMPLE + %d TSTAMP = %d words (exhaustive over masks/pins/modes/edges/chain);\n"
    output_words sample_words tstamp_words !words;
  Printf.printf
    "         raw opcode-7 sweep = %d random words (the v2 analogue of cosim's 20000-word v1 check).\n"
    random_words;
  Printf.printf "         total assertions = %d.\n" !checks;
  if !fails = 0 then
    Printf.printf
      "v2equiv: PASS -- 0 mismatches. SETM/SAMPLE/TSTAMP: single-source encode/decode == builders == RTL decoder functor (Bits).\n"
  else begin
    Printf.eprintf "v2equiv: %d assertion(s) FAILED\n" !fails;
    exit 1
  end
