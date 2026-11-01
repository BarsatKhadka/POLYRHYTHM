(* cosim.ml -- agreement 3 (decoder link): the Hardcaml decoder functor,
   instantiated at Bits, must agree with Isa.decode on every word -- so the RTL
   (same functor at Signal) decodes exactly what the emulator/assembler do.
   Checked over the real UART/SPI/I2C programs' words plus a pseudo-random sweep. *)

open Hardcaml

let fails = ref 0
let check name cond = if not cond then (Printf.eprintf "FAIL: %s\n" name; incr fails)

(* decode [w] with the Hardcaml functor at Bits, return the four raw fields *)
let rtl_decode w =
  let f = Decoder.B.decode (Bits.of_int ~width:32 w) in
  ( Bits.to_int f.opcode, Bits.to_int f.pin, Bits.to_int f.flags, Bits.to_int f.operand )

let agree w =
  let (o, p, fl, op) = rtl_decode w in
  let d = Isa.decode w in
  let o' = Isa.opcode_to_int d.op in
  check (Printf.sprintf "0x%08X: rtl(op=%d,pin=%d,fl=%d,opd=%d) = isa(%d,%d,%d,%d)"
           w o p fl op o' d.pin d.flags d.operand)
    (o = o' && p = d.pin && fl = d.flags && op = d.operand)

(* words from the real programs (encoded via the single source of truth) *)
let program_words =
  List.map Isa.encode
    Isa.[ load 0x55; setc ~counter:0 7; set ~pin:0 ~delay:433 Low;
          shift ~pin:0 (); brnz ~counter:0 ~target:3; set ~pin:0 ~delay:433 High;
          set_cfg ~reg:0 1; set ~pin:3 ~delay:434 Low;
          brpin ~pin:4 ~level:1 ~target:17; waitpin ~pin:5 ~level:1 ]

let () =
  List.iter agree program_words;
  (* pseudo-random sweep over the encodable space *)
  let seed = ref 0x12345 in
  let rnd () = seed := (!seed * 1103515245 + 12345) land 0x3FFFFFFF; !seed in
  for _ = 1 to 20000 do
    (* build a *valid* word: opcode 0..6, any pin/flags/operand *)
    let op = (rnd ()) mod 7 in
    let w = (op lsl Isa.op_lo)
            lor ((rnd () land 0xF) lsl Isa.pin_lo)
            lor ((rnd () land 0xFF) lsl Isa.flags_lo)
            lor (rnd () land 0xFFFF)
    in
    agree w
  done;
  if !fails = 0 then
    Printf.printf "cosim: decoder functor (Bits) == Isa.decode on %d program words + 20000 random words.\n"
      (List.length program_words)
  else (Printf.eprintf "cosim: %d FAILED\n" !fails; exit 1)
