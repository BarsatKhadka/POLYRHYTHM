(* seq.ml -- the sequencer datapath (moved from rtl/sequencer.ml into a library
   so it can be both emitted to Verilog AND driven in Cyclesim for the
   emulator<->RTL co-simulation. Implements fetch/decode/execute for the seven
   verbs, the register file, and the queue-write port. *)

open Hardcaml
open Hardcaml.Signal

(* opcodes *)
let op_load = 0 and op_set = 1 and op_shift = 2 and op_setc = 3
and op_brnz = 4 and op_brpin = 5 and op_waitpin = 6

let create () =
  let clock = input "clock" 1 in
  let clear = input "clear" 1 in
  let instr = input "instr" 32 in      (* fetched word from program SRAM *)
  let pin_in = input "pin_in" 16 in    (* sampled pin levels *)
  let q_ready = input "q_ready" 1 in   (* queue can accept an entry *)
  let q_empty = input "q_empty" 1 in   (* queue has drained (for SYNC) *)
  let spec = Reg_spec.create ~clear () ~clock in

  let opcode  = select instr 31 28 in
  let pin     = select instr 27 24 in
  let flags   = select instr 23 16 in
  let operand = select instr 15 0 in
  let is_cfg  = bit flags 7 in
  let value   = select flags 1 0 in
  let level   = bit flags 0 in
  let ctr_sel = bit flags 2 in
  let chain   = bit flags 3 in

  let pc      = Always.Variable.reg spec ~enable:vdd ~width:9 in
  let shifter = Always.Variable.reg spec ~enable:vdd ~width:32 in
  let ctr_a   = Always.Variable.reg spec ~enable:vdd ~width:8 in
  let ctr_b   = Always.Variable.reg spec ~enable:vdd ~width:8 in
  let now     = Always.Variable.reg spec ~enable:vdd ~width:16 in
  let stalled = Always.Variable.reg spec ~enable:vdd ~width:1 in
  (* two-phase fetch: the program SRAM is registered (1-cycle read latency), so
     phase 0 presents [pc] to the SRAM and phase 1 decodes/executes the returned
     word. Correct for the real macro; the appointment timing is unchanged
     because the time base, not the fetch rate, governs edge timing. *)
  let fetch_phase = Always.Variable.reg spec ~enable:vdd ~width:1 in

  let q_write = Always.Variable.wire ~default:gnd in
  let q_delta = Always.Variable.wire ~default:(zero 16) in
  let q_pin   = Always.Variable.wire ~default:(zero 4) in
  let q_value = Always.Variable.wire ~default:(zero 2) in
  let q_chain = Always.Variable.wire ~default:gnd in

  let sel_ctr = mux2 ctr_sel ctr_b.value ctr_a.value in
  let pin_lvl = mux pin (List.init 16 (fun i -> bit pin_in i)) in
  let sync_ok = q_empty in

  Always.(compile [
    stalled <-- gnd;
    fetch_phase <-- (~: (fetch_phase.value));
    if_ (fetch_phase.value ==:. 1) [
    if_ (opcode ==:. op_load)
      [ shifter <-- uresize operand 32
      ; pc <-- pc.value +:. 1 ]
    @@ elif (opcode ==:. op_set)
      [ if_ is_cfg
          [ pc <-- pc.value +:. 1 ]
          [ if_ q_ready
              [ q_write <-- vdd
              ; q_delta <-- operand
              ; q_pin   <-- pin
              ; q_value <-- value
              ; q_chain <-- chain
              ; now     <-- now.value +: operand
              ; pc      <-- pc.value +:. 1 ]
              [ stalled <-- vdd ] ] ]
    @@ elif (opcode ==:. op_shift)
      [ if_ q_ready
          [ q_write <-- vdd
          ; q_delta <-- operand
          ; q_pin   <-- pin
          ; q_value <-- uresize (lsb shifter.value) 2
          ; q_chain <-- chain
          ; shifter <-- (gnd @: msbs shifter.value)
          ; now     <-- now.value +: operand
          ; pc      <-- pc.value +:. 1 ]
          [ stalled <-- vdd ] ]
    @@ elif (opcode ==:. op_setc)
      [ if_ ctr_sel [ ctr_b <-- select operand 7 0 ] [ ctr_a <-- select operand 7 0 ]
      ; pc <-- pc.value +:. 1 ]
    @@ elif (opcode ==:. op_brnz)
      [ if_ (sel_ctr ==:. 0)
          [ pc <-- pc.value +:. 1 ]
          [ if_ ctr_sel [ ctr_b <-- ctr_b.value -:. 1 ] [ ctr_a <-- ctr_a.value -:. 1 ]
          ; pc <-- select operand 8 0 ] ]
    @@ elif (opcode ==:. op_brpin)
      [ if_ sync_ok
          [ if_ (pin_lvl ==: level)
              [ pc <-- select operand 8 0 ]
              [ pc <-- pc.value +:. 1 ] ]
          [ stalled <-- vdd ] ]
    @@ elif (opcode ==:. op_waitpin)
      (* Match the emulator (emu.ml WAITPIN): while waiting, advance schedule
         time (`now <- now + 1`) so post-wait appointments are scheduled in the
         future relative to real time. The sync_ok (queue-drained) gate ensures
         the time base tb has caught up to `now` before we start ticking, so
         `now` and `tb` then advance in lockstep through the wait -- without this
         the RTL froze `now`, stranding every post-wait appointment (tb runs past
         its key). *)
      [ if_ sync_ok
          [ if_ (pin_lvl ==: level)
              [ pc <-- pc.value +:. 1 ]
              [ now <-- now.value +:. 1
              ; stalled <-- vdd ] ]
          [ stalled <-- vdd ] ]
    @@ [ pc <-- pc.value +:. 1 ] ]
    []
  ]);

  Circuit.create_exn ~name:"sequencer"
    [ output "pc" pc.value
    ; output "now" now.value          (* schedule time = the current appointment's fire-time *)
    ; output "q_write" q_write.value
    ; output "q_delta" q_delta.value
    ; output "q_pin" q_pin.value
    ; output "q_value" q_value.value
    ; output "q_chain" q_chain.value
    ; output "stalled" stalled.value
    ; output "shifter" shifter.value ]
