(* isa.ml -- the single source of truth for the PE-Chip instruction set.

   This is methodology.md Layer 0 (the keystone) and framework.md's compile
   target. Everything downstream is a pure function of the definitions here:
     - the assembler / disassembler (this file)
     - the cycle-accurate emulator's decode (uses [decode])
     - the Hardcaml RTL decoder (a later module folds over the same fields)
   so the golden model, the hardware, the assembler and the docs cannot drift.

   Word layout (architecture.md S4), 32 bits -- one SRAM word per instruction:

     [31:28] opcode   [27:24] pin   [23:16] flags   [15:0] operand(delay/number)

   The ISA is FROZEN (7 verbs, 32-bit). This module is the backend that a tiny
   synchronous-dataflow DSL residualizes onto (framework.md). *)

type opcode = LOAD | SET | SHIFT | SETC | BRNZ | BRPIN | WAITPIN

let all_opcodes = [ LOAD; SET; SHIFT; SETC; BRNZ; BRPIN; WAITPIN ]

let opcode_to_int = function
  | LOAD -> 0 | SET -> 1 | SHIFT -> 2 | SETC -> 3
  | BRNZ -> 4 | BRPIN -> 5 | WAITPIN -> 6

let opcode_of_int = function
  | 0 -> LOAD | 1 -> SET | 2 -> SHIFT | 3 -> SETC
  | 4 -> BRNZ | 5 -> BRPIN | 6 -> WAITPIN
  | n -> invalid_arg (Printf.sprintf "isa: unknown opcode %d" n)

let mnemonic = function
  | LOAD -> "LOAD" | SET -> "SET" | SHIFT -> "SHIFT" | SETC -> "SETC"
  | BRNZ -> "BRNZ" | BRPIN -> "BRPIN" | WAITPIN -> "WAITPIN"

(* SET value field, flags[1:0]: a pin can be driven low, high, or released. *)
type value = Low | High | HiZ
let value_to_int = function Low -> 0 | High -> 1 | HiZ -> 2
let value_to_string = function Low -> "0" | High -> "1" | HiZ -> "Z"

(* flag-bit positions within the 8-bit flags field (architecture.md S3/S4).
   value occupies flags[1:0]; level (BRPIN/WAITPIN) is flags[0]. *)
let b_is_cfg = 7
let b_chain = 3
let b_ctr_sel = 2

(* Field layout as shared constants -- the ONE place the bit positions live, so
   the OCaml decode (below) and the Hardcaml RTL decoder (lib/decoder) select
   the same bits. [lo] is the low bit, [w] the width. *)
let op_lo = 28 and op_w = 4
let pin_lo = 24 and pin_w = 4
let flags_lo = 16 and flags_w = 8
let operand_lo = 0 and operand_w = 16

(* A fully-decoded instruction word -- the shared representation. *)
type t = {
  op : opcode;
  pin : int;      (* 0..15 *)
  flags : int;    (* 0..255 *)
  operand : int;  (* 0..65535 : delay, loop count, branch target, or immediate *)
}

let field v lo width = (v lsr lo) land ((1 lsl width) - 1)

let encode t =
  if t.pin land 0xF <> t.pin then invalid_arg "isa.encode: pin exceeds 4 bits";
  if t.flags land 0xFF <> t.flags then invalid_arg "isa.encode: flags exceed 8 bits";
  if t.operand land 0xFFFF <> t.operand then invalid_arg "isa.encode: operand exceeds 16 bits";
  (opcode_to_int t.op lsl op_lo)
  lor (t.pin lsl pin_lo)
  lor (t.flags lsl flags_lo)
  lor (t.operand lsl operand_lo)

let decode w = {
  op = opcode_of_int (field w op_lo op_w);
  pin = field w pin_lo pin_w;
  flags = field w flags_lo flags_w;
  operand = field w operand_lo operand_w;
}

(* flag accessors *)
let is_cfg t = field t.flags b_is_cfg 1 = 1
let chain t = field t.flags b_chain 1 = 1
let ctr_sel t = field t.flags b_ctr_sel 1
let value_bits t = t.flags land 0b11
let level t = t.flags land 1

(* ---- shallow-embedded assembler: build instructions in OCaml ---- *)
let flag b on = if on then 1 lsl b else 0

let load imm = { op = LOAD; pin = 0; flags = 0; operand = imm land 0xFFFF }

let set ?(delay = 0) ?(chain = false) ~pin value =
  { op = SET; pin;
    flags = value_to_int value lor flag b_chain chain;
    operand = delay land 0xFFFF }

let set_cfg ~reg imm =
  { op = SET; pin = reg; flags = 1 lsl b_is_cfg; operand = imm land 0xFFFF }

let shift ?(delay = 0) ?(chain = false) ~pin () =
  { op = SHIFT; pin; flags = flag b_chain chain; operand = delay land 0xFFFF }

let setc ~counter n =
  { op = SETC; pin = 0; flags = flag b_ctr_sel (counter = 1); operand = n land 0xFFFF }

let brnz ~counter ~target =
  { op = BRNZ; pin = 0; flags = flag b_ctr_sel (counter = 1); operand = target land 0x1FF }

let brpin ~pin ~level ~target =
  { op = BRPIN; pin; flags = level land 1; operand = target land 0x1FF }

let waitpin ~pin ~level = { op = WAITPIN; pin; flags = level land 1; operand = 0 }

(* ---- disassembler ---- *)
let to_string t =
  let d = if t.operand <> 0 then Printf.sprintf " [%d]" t.operand else "" in
  let ch = if chain t then " {chain}" else "" in
  match t.op with
  | LOAD -> Printf.sprintf "LOAD %d" t.operand
  | SET when is_cfg t -> Printf.sprintf "SET cfg%d, %d" t.pin t.operand
  | SET ->
    let v = match value_bits t with 0 -> "0" | 1 -> "1" | 2 -> "Z" | _ -> "?" in
    Printf.sprintf "SET p%d, %s%s%s" t.pin v ch d
  | SHIFT -> Printf.sprintf "SHIFT p%d%s%s" t.pin ch d
  | SETC -> Printf.sprintf "SETC c%d, %d" (ctr_sel t) t.operand
  | BRNZ -> Printf.sprintf "BRNZ c%d, ->%d" (ctr_sel t) t.operand
  | BRPIN -> Printf.sprintf "BRPIN p%d, %d, ->%d" t.pin (level t) t.operand
  | WAITPIN -> Printf.sprintf "WAITPIN p%d, %d" t.pin (level t)

let _ = all_opcodes
let _ = mnemonic
let _ = value_to_string
