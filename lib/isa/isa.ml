(* isa.ml -- the single source of truth for the PE-Chip instruction set.

   This is methodology.md Layer 0 (the keystone) and framework.md's compile
   target. Everything downstream is a pure function of the definitions here:
     - the assembler / disassembler (this file)
     - the cycle-accurate emulator's decode (uses [decode])
     - the Hardcaml RTL decoder (a later module folds over the same fields)
   so the golden model, the hardware, the assembler and the docs cannot drift.

   Word layout (architecture.md S4), 32 bits -- one SRAM word per instruction:

     [31:28] opcode   [27:24] pin   [23:16] flags   [15:0] operand(delay/number)

   ISA v1 was 7 verbs. v2 (ISA-v2 batch, A2) adds SETM -- an atomic multi-pin
   write -- as opcode 7; this is the one ISA-changing addition in the current
   batch and is frozen by A16. This module is the backend that a tiny
   synchronous-dataflow DSL residualizes onto (framework.md). *)

(* CRC (opcode 8, ISA-v3 arithmetic batch): the one additive arithmetic verb. It drives
   the on-chip reflected-LFSR CRC coprocessor (CRC16-USB), OFF the appointment fire path,
   so zero-jitter is untouched. mode = flags[1:0]: 0=INIT (crc<-0xFFFF), 1=FEED (fold
   shifter[7:0] in, LSB-first), 2=READ (shifter <- crc^0xFFFF). Does not advance time. *)
type opcode = LOAD | SET | SHIFT | SETC | BRNZ | BRPIN | WAITPIN | SETM | CRC

let all_opcodes = [ LOAD; SET; SHIFT; SETC; BRNZ; BRPIN; WAITPIN; SETM; CRC ]

let opcode_to_int = function
  | LOAD -> 0 | SET -> 1 | SHIFT -> 2 | SETC -> 3
  | BRNZ -> 4 | BRPIN -> 5 | WAITPIN -> 6 | SETM -> 7 | CRC -> 8

let opcode_of_int = function
  | 0 -> LOAD | 1 -> SET | 2 -> SHIFT | 3 -> SETC
  | 4 -> BRNZ | 5 -> BRPIN | 6 -> WAITPIN | 7 -> SETM | 8 -> CRC
  | n -> invalid_arg (Printf.sprintf "isa: unknown opcode %d" n)

let mnemonic = function
  | LOAD -> "LOAD" | SET -> "SET" | SHIFT -> "SHIFT" | SETC -> "SETC"
  | BRNZ -> "BRNZ" | BRPIN -> "BRPIN" | WAITPIN -> "WAITPIN" | SETM -> "SETM" | CRC -> "CRC"

(* CRC verb modes, flags[1:0] *)
let crc_init = 0 and crc_feed = 1 and crc_read = 2

(* SET value field, flags[1:0]: a pin can be driven low, high, or released. *)
type value = Low | High | HiZ
let value_to_int = function Low -> 0 | High -> 1 | HiZ -> 2
let value_to_string = function Low -> "0" | High -> "1" | HiZ -> "Z"

(* SETM drive mode (A2), flags[1:0]: how the masked pins' output-enable is handled.
   Reuses the SET value code points so HiZ keeps its meaning: Drive=00 actively
   drives the masked pins to the staged values; Release=10 (HiZ) lets the masked
   (bidirectional) pins go, clearing their uio_oe bits. 01/11 reserved -> Drive. *)
type drive_mode = Drive | Release
let drive_mode_to_int = function Drive -> 0 | Release -> 2
let drive_mode_of_int = function 2 -> Release | _ -> Drive
let drive_mode_to_string = function Drive -> "DRIVE" | Release -> "HIZ"

(* flag-bit positions within the 8-bit flags field (architecture.md S3/S4).
   value occupies flags[1:0]; level (BRPIN/WAITPIN) is flags[0]. *)
let b_is_cfg = 7
let b_chain = 3
let b_ctr_sel = 2

(* A3 input appointments reuse the SETM family (op 7) with a 2-bit "kind" in
   flags[5:4]: 00 OUTPUT (the A2 masked write), 01 SAMPLE (capture pin_in[mask] at
   the fire time into the RX path), 10 TSTAMP (arm an edge watch; latch the time
   base on the chosen edge). For TSTAMP, flags[0] selects the edge (1 = rising).
   See docs/input_appointments.md. *)
let b_kind_lo = 4   (* flags[5:4] *)
(* RxLoad (kind=11, A-item bridge/parse): pop the RX FIFO head into the accumulator
   so firmware can re-emit received data (an on-chip protocol bridge, B8) or
   compare-and-branch on it (A10). Closes the receive->datapath feedback loop. *)
type setm_kind = Output | Sample | Tstamp | RxLoad
let setm_kind_to_int = function Output -> 0 | Sample -> 1 | Tstamp -> 2 | RxLoad -> 3
let setm_kind_of_int = function 1 -> Sample | 2 -> Tstamp | 3 -> RxLoad | _ -> Output
let setm_kind_to_string = function
  | Output -> "OUT" | Sample -> "SAMPLE" | Tstamp -> "TSTAMP" | RxLoad -> "RXLD"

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
let crc_mode t = t.flags land 0b11   (* CRC verb mode (flags[1:0]) *)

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

(* CRC (arithmetic coprocessor verb): [mode] is crc_init | crc_feed | crc_read. FEED
   folds the low 8 bits of the accumulator (shifter) into the CRC16; READ writes the
   finished CRC (crc^0xFFFF) back into the accumulator so it can be SHIFTed out. *)
let crc ~mode = { op = CRC; pin = 0; flags = mode land 0b11; operand = 0 }

(* SETM (A2): an atomic masked write. [mask] selects the pins to move (one bit per
   pin, 16 pins); the per-pin target levels are staged in the accumulator by a
   preceding LOAD, so the usage is  [load values; setm ~mask ~mode ()].  [mode] is
   Drive (actively drive the masked pins) or Release (let the masked uio pins go
   HiZ). operand carries the 16-bit mask; flags[1:0] carries the drive mode. SETM
   schedules at the current time cursor (a zero-delay write), like a chained SET. *)
let setm ?(chain = false) ~mask ~mode () =
  { op = SETM; pin = 0;
    flags = drive_mode_to_int mode lor flag b_chain chain
            lor (setm_kind_to_int Output lsl b_kind_lo);
    operand = mask land 0xFFFF }

(* A3: SAMPLE -- at the current time cursor, capture pin_in[mask] into the RX path
   (kind=01). TSTAMP -- arm a watch on the one-hot `pin`; latch the time base on the
   next [edge] (kind=10, flags[0]=rising?). Both are SETM-family words. *)
type edge = Rising | Falling
let sample ~mask () =
  { op = SETM; pin = 0;
    flags = setm_kind_to_int Sample lsl b_kind_lo;
    operand = mask land 0xFFFF }
let tstamp ~pin ~edge () =
  { op = SETM; pin = 0;
    flags = (setm_kind_to_int Tstamp lsl b_kind_lo) lor (match edge with Rising -> 1 | Falling -> 0);
    operand = (1 lsl (pin land 0xF)) land 0xFFFF }
(* RXLD: pop the RX FIFO head into the accumulator (for bridge/parse). *)
let rxld () =
  { op = SETM; pin = 0; flags = setm_kind_to_int RxLoad lsl b_kind_lo; operand = 0 }

(* kind accessor for a decoded SETM word *)
let setm_kind t = setm_kind_of_int ((t.flags lsr b_kind_lo) land 0b11)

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
  | SETM ->
    (match setm_kind t with
     | Sample -> Printf.sprintf "SAMPLE mask=0x%04X" t.operand
     | Tstamp -> Printf.sprintf "TSTAMP pin=0x%04X %s" t.operand
                   (if t.flags land 1 = 1 then "rising" else "falling")
     | RxLoad -> "RXLD"
     | Output ->
       Printf.sprintf "SETM mask=0x%04X %s%s" t.operand
         (drive_mode_to_string (drive_mode_of_int (t.flags land 0b11)))
         (if chain t then " {chain}" else ""))
  | CRC ->
    let m = match crc_mode t with 0 -> "INIT" | 1 -> "FEED" | 2 -> "READ" | _ -> "?" in
    Printf.sprintf "CRC %s" m

let _ = all_opcodes
let _ = mnemonic
let _ = value_to_string
let _ = drive_mode_to_string
let _ = setm_kind_to_string
