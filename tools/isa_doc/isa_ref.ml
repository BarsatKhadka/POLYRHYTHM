(* isa_ref.ml -- generate the ISA reference manual from the ONE definition.

   D2 (generated ISA reference): this module is a pure function of the [Isa]
   module. The field layout, every opcode's encoding, and the disassembly are
   all derived -- nothing is hand-copied. The committed docs/isa_reference.md is
   this [generate ()] output; the isaref drift test re-runs it and fails CI if
   the manual and the definition ever disagree. *)

open Isa

(* --- the field layout, pulled straight from the Isa constants --- *)
let fields =
  [ ("op", op_lo, op_w)
  ; ("pin", pin_lo, pin_w)
  ; ("flags", flags_lo, flags_w)
  ; ("operand", operand_lo, operand_w)
  ]

(* the full instruction width is the top of the highest field *)
let word_bits =
  List.fold_left (fun acc (_, lo, w) -> max acc (lo + w)) 0 fields

(* render a width-bit field value as a binary string (MSB first) *)
let bits_of value width =
  String.init width (fun i -> if (value lsr (width - 1 - i)) land 1 = 1 then '1' else '0')

(* split an encoded word into its fields (high -> low), each as a bit group *)
let encoding_pattern word =
  fields
  |> List.map (fun (_, lo, w) -> bits_of (field word lo w) w)
  |> String.concat " "

(* --- per-opcode metadata: a representative builder call, its operands and a
   one-line semantics. The resulting instruction is built with the real builder
   functions, so its encoding below is derived, never transcribed. --- *)
let spec = function
  | LOAD ->
    ( "load 42"
    , load 42
    , "operand = imm[15:0]"
    , "Load a 16-bit immediate into the accumulator (shift source / constants)." )
  | SET ->
    ( "set ~pin:3 High"
    , set ~pin:3 High
    , "pin, value in {0,1,Z}, ?delay, ?chain"
    , "Drive pin to a logic value (0, 1 or Hi-Z) after an optional delay; chain groups simultaneous pin updates." )
  | SHIFT ->
    ( "shift ~pin:3 ()"
    , shift ~pin:3 ()
    , "pin, ?delay, ?chain"
    , "Shift the accumulator one bit out onto pin, with optional delay and chaining." )
  | SETC ->
    ( "setc ~counter:0 5"
    , setc ~counter:0 5
    , "counter c0/c1, n"
    , "Load loop counter c0 or c1 with an iteration count." )
  | BRNZ ->
    ( "brnz ~counter:0 ~target:7"
    , brnz ~counter:0 ~target:7
    , "counter c0/c1, target"
    , "Branch to target while the selected counter is nonzero, decrementing it." )
  | BRPIN ->
    ( "brpin ~pin:3 ~level:1 ~target:7"
    , brpin ~pin:3 ~level:1 ~target:7
    , "pin, level, target"
    , "Branch to target when pin currently matches level." )
  | WAITPIN ->
    ( "waitpin ~pin:3 ~level:1"
    , waitpin ~pin:3 ~level:1
    , "pin, level"
    , "Stall the sequencer until pin reaches level." )
  | SETM ->
    ( "setm ~mask:0x0003 ~mode:Drive ()"
    , setm ~mask:0x0003 ~mode:Drive ()
    , "operand = mask[15:0], flags[1:0] = mode (Drive/HiZ); accumulator = per-pin values"
    , "Atomic multi-pin write (A2): drive every masked pin to its staged accumulator bit on a single cycle, with no observable intermediate state; mode selects active drive or HiZ release of the masked bidirectional pins." )
  | CRC ->
    ( "crc ~mode:crc_feed"
    , crc ~mode:crc_feed
    , "flags[1:0] = mode: 0 INIT, 1 FEED (fold accumulator[7:0]), 2 READ (accumulator <- CRC)"
    , "Arithmetic coprocessor (CRC16-USB), off the appointment fire path: INIT resets the CRC, FEED folds the low byte of the accumulator in (LSB-first), READ writes the finished CRC back to the accumulator to be shifted out. Zero-jitter is unaffected (no appointment, no time advance)." )

let generate () =
  let b = Buffer.create 4096 in
  let p fmt = Printf.ksprintf (Buffer.add_string b) fmt in
  p "# PE-Chip ISA reference\n\n";
  p "<!-- GENERATED FILE -- do not edit by hand.\n";
  p "     Source of truth: lib/isa/isa.ml. Regenerate with:\n";
  p "       dune exec ./tools/isa_doc/isa_doc.exe > docs/isa_reference.md\n";
  p "     The isaref drift test (test/isaref) fails CI if this file and the\n";
  p "     Isa definition ever disagree. -->\n\n";
  p "The instruction set is frozen: %d verbs, one %d-bit SRAM word per \
      instruction. Every table below is derived from the `Isa` module, so the \
      assembler, the emulator decode, the Hardcaml RTL decoder and this manual \
      cannot drift.\n\n"
    (List.length all_opcodes) word_bits;

  (* --- word layout --- *)
  p "## Word layout\n\n";
  p "| Field | Bit range | Width |\n";
  p "|-------|-----------|-------|\n";
  List.iter
    (fun (name, lo, w) -> p "| `%s` | [%d:%d] | %d |\n" name (lo + w - 1) lo w)
    fields;
  p "\n";

  (* --- flag bits, derived from the Isa flag constants --- *)
  p "## Flag bits (within `flags[7:0]`)\n\n";
  p "| Bit | Meaning |\n";
  p "|-----|---------|\n";
  p "| flags[%d] | `is_cfg` -- SET targets a config register |\n" b_is_cfg;
  p "| flags[%d] | `chain` -- group with the next pin update |\n" b_chain;
  p "| flags[%d] | `ctr_sel` -- select counter c0/c1 (SETC/BRNZ) |\n" b_ctr_sel;
  p "| flags[1:0] | `value` -- SET drive level |\n";
  p "| flags[0] | `level` -- BRPIN/WAITPIN polarity |\n";
  p "\n";

  (* --- SET drive values, derived from the value enum --- *)
  p "## SET drive values (`flags[1:0]`)\n\n";
  p "| Value | Bits | Symbol |\n";
  p "|-------|------|--------|\n";
  List.iter
    (fun v ->
      let name = match v with Low -> "Low" | High -> "High" | HiZ -> "HiZ" in
      p "| `%s` | %s | %s |\n" name (bits_of (value_to_int v) 2) (value_to_string v))
    [ Low; High; HiZ ];
  p "\n";

  (* --- opcode summary --- *)
  p "## Opcodes\n\n";
  p "| Mnemonic | op | Operands | Semantics |\n";
  p "|----------|----|----------|-----------|\n";
  List.iter
    (fun op ->
      let _, _, operands, semantics = spec op in
      p "| `%s` | %s (%d) | %s | %s |\n"
        (mnemonic op)
        (bits_of (opcode_to_int op) op_w)
        (opcode_to_int op) operands semantics)
    all_opcodes;
  p "\n";

  (* --- representative encodings (fully derived from the builders) --- *)
  p "## Representative encodings\n\n";
  p "Field groups below are `%s` (high to low).\n\n"
    (String.concat " " (List.map (fun (n, _, _) -> n) fields));
  p "| Mnemonic | Builder call | Binary | Hex | Disassembly |\n";
  p "|----------|--------------|--------|-----|-------------|\n";
  List.iter
    (fun op ->
      let call, inst, _, _ = spec op in
      let w = encode inst in
      p "| `%s` | `%s` | `%s` | `0x%08X` | `%s` |\n"
        (mnemonic op) call (encoding_pattern w) w (to_string inst))
    all_opcodes;
  p "\n";
  Buffer.contents b
