(* decoder.ml -- the instruction decoder as ONE functor over any Hardcaml
   Comb.S, so the exact same code is:
     - the RTL decoder  (Make (Hardcaml.Signal))  -> emitted to Verilog
     - a bit-level function (Make (Hardcaml.Bits)) -> checked == Isa.decode
   It selects the shared field constants from isa.ml, so RTL, emulator, and
   assembler cannot disagree about the encoding by construction.
   (methodology.md Layer 0/1, agreement 3: "the hardware implements the ISA".) *)

open Hardcaml

module Make (C : Comb.S) = struct
  open C

  type fields = { opcode : t; pin : t; flags : t; operand : t }

  let field instr ~lo ~w = select instr (lo + w - 1) lo

  let decode instr =
    { opcode  = field instr ~lo:Isa.op_lo      ~w:Isa.op_w;
      pin     = field instr ~lo:Isa.pin_lo     ~w:Isa.pin_w;
      flags   = field instr ~lo:Isa.flags_lo   ~w:Isa.flags_w;
      operand = field instr ~lo:Isa.operand_lo ~w:Isa.operand_w }
end

(* bit-level instantiation, for the equivalence test *)
module B = Make (Bits)

(* RTL instantiation, emitted to Verilog *)
let circuit () =
  let open Signal in
  let module S = Make (Signal) in
  let instr = input "instr" 32 in
  let f = S.decode instr in
  Circuit.create_exn ~name:"decoder"
    [ output "opcode" f.opcode
    ; output "pin" f.pin
    ; output "flags" f.flags
    ; output "operand" f.operand ]
