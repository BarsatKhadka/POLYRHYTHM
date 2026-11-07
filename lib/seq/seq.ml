(* seq.ml -- the sequencer datapath (moved from rtl/sequencer.ml into a library
   so it can be both emitted to Verilog AND driven in Cyclesim for the
   emulator<->RTL co-simulation. Implements fetch/decode/execute for the seven
   verbs, the register file, and the queue-write port. *)

open Hardcaml
open Hardcaml.Signal

(* opcodes *)
let op_load = 0 and op_set = 1 and op_shift = 2 and op_setc = 3
and op_brnz = 4 and op_brpin = 5 and op_waitpin = 6 and op_setm = 7
and op_crc = 8   (* arithmetic coprocessor verb (CRC16-USB), off the fire path *)

(* [fetch_phases] = cycles per instruction fetch. 2 (default) suits a 1-cycle registered
   memory read (flop program memory). 3 suits a SRAM hard-macro whose slow-corner
   clock-to-Q, plus one SoC-side instruction pipeline register, needs an extra wait cycle so
   decode starts from a settled (registered) instruction -- splitting SRAM-clk->reg and
   reg->decode into separate cycles. Emitted timing is unchanged either way: the time base,
   not the fetch rate, governs edge timing. *)
let create ?(fetch_phases = 2) () =
  let exec_phase = fetch_phases - 1 in
  let pw = if fetch_phases > 2 then 2 else 1 in
  let clock = input "clock" 1 in
  let clear = input "clear" 1 in
  let instr = input "instr" 32 in      (* fetched word from program SRAM *)
  let pin_in = input "pin_in" 16 in    (* sampled pin levels *)
  let q_ready = input "q_ready" 1 in   (* queue can accept an entry *)
  let q_empty = input "q_empty" 1 in   (* queue has drained (for SYNC) *)
  let rx_data = input "rx_data" 16 in  (* RXLD: RX FIFO head, popped into the accumulator *)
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
  let setm_kind = select flags 5 4 in  (* A3: 00 OUTPUT, 01 SAMPLE, 10 TSTAMP *)

  let pc      = Always.Variable.reg spec ~enable:vdd ~width:9 in
  let shifter = Always.Variable.reg spec ~enable:vdd ~width:32 in
  let crc     = Always.Variable.reg spec ~enable:vdd ~width:16 in  (* CRC16-USB coprocessor *)
  let ctr_a   = Always.Variable.reg spec ~enable:vdd ~width:8 in
  let ctr_b   = Always.Variable.reg spec ~enable:vdd ~width:8 in
  let now     = Always.Variable.reg spec ~enable:vdd ~width:32 in
  let stalled = Always.Variable.reg spec ~enable:vdd ~width:1 in
  (* shift configuration (SET cfg0 = direction, cfg1 = width), matching the emulator.
     msb_first: 0 = LSB-first (default), 1 = MSB-first. shiftw: raw frame width; 0 means
     8 (so it resets to the default-8 behaviour). Only MSB-first uses the width -- it
     selects which bit (width-1) is the "top" of the frame; LSB-first ignores it, exactly
     as emu.ml does. *)
  let msb_first = Always.Variable.reg spec ~enable:vdd ~width:1 in
  let shiftw    = Always.Variable.reg spec ~enable:vdd ~width:6 in
  (* two-phase fetch: the program SRAM is registered (1-cycle read latency), so
     phase 0 presents [pc] to the SRAM and phase 1 decodes/executes the returned
     word. Correct for the real macro; the appointment timing is unchanged
     because the time base, not the fetch rate, governs edge timing. *)
  let fetch_phase = Always.Variable.reg spec ~enable:vdd ~width:pw in

  let q_write = Always.Variable.wire ~default:gnd in
  let q_delta = Always.Variable.wire ~default:(zero 16) in
  let q_pin   = Always.Variable.wire ~default:(zero 4) in
  let q_value = Always.Variable.wire ~default:(zero 2) in
  let q_chain = Always.Variable.wire ~default:gnd in
  (* A2 SETM side-band: when q_is_setm, the appointment is an atomic masked write
     whose mask is q_mask, values are the accumulator (shifter) low 16 bits, and
     output-enable discipline is q_mode. pe_soc expands legacy SET/SHIFT into the
     same wide (mask,values,mode) form at insert, so the PIFO carries one shape. *)
  let q_is_setm = Always.Variable.wire ~default:gnd in
  let q_mask    = Always.Variable.wire ~default:(zero 16) in
  let q_mode    = Always.Variable.wire ~default:(zero 2) in
  (* A3 input appointments: q_kind tags the queued appointment (00 OUTPUT /
     01 SAMPLE); TSTAMP does not queue -- it arms the edge-capture unit via
     q_arm/q_watch/q_edge consumed in pe_soc. *)
  let q_kind  = Always.Variable.wire ~default:(zero 2) in
  let q_arm   = Always.Variable.wire ~default:gnd in
  let q_watch = Always.Variable.wire ~default:(zero 16) in
  let q_edge  = Always.Variable.wire ~default:gnd in
  (* RXLD (SETM kind=11): pop the RX FIFO head (rx_data) into the accumulator, so
     firmware can re-emit received data (bridge, B8) or branch on it (A10). *)
  let rx_pop_req = Always.Variable.wire ~default:gnd in

  let sel_ctr = mux2 ctr_sel ctr_b.value ctr_a.value in
  let pin_lvl = mux pin (List.init 16 (fun i -> bit pin_in i)) in
  let sync_ok = q_empty in
  (* shift datapath: effective width (0 => 8); MSB-first reads bit (width-1) and shifts
     left, LSB-first reads bit 0 and shifts right. No width mask is needed because we
     always read bit (width-1): a plain left shift makes bit (width-1) step down the
     frame exactly as the emulator's masked shift does. *)
  let eff_w        = mux2 (shiftw.value ==:. 0) (of_int ~width:6 8) shiftw.value in
  let msb_idx      = uresize (eff_w -:. 1) 5 in
  let msb_bit      = mux msb_idx (List.init 32 (fun i -> bit shifter.value i)) in
  let shift_out    = mux2 msb_first.value msb_bit (lsb shifter.value) in
  (* width mask = low eff_w bits set; MSB-first masks the frame each shift so a later
     width change can't resurrect bits the emulator dropped (emu: (sh<<1) land (2^w-1)). *)
  let width_mask   = concat_lsb (List.init 32 (fun i -> of_int ~width:6 i <: eff_w)) in
  let shifter_next = mux2 msb_first.value ((lsbs shifter.value @: gnd) &: width_mask)
                                          (gnd @: msbs shifter.value) in

  (* CRC16-USB (reflected poly 0xA001) one-step and byte-feed, combinational; mirrors
     emu.ml's CRC verb. [gnd @: msbs c] is a 1-bit logical right shift of the 16-bit crc. *)
  let crc_poly = of_int ~width:16 0xA001 in
  let crc_step c = mux2 (lsb c) ((gnd @: msbs c) ^: crc_poly) (gnd @: msbs c) in
  let crc_feed_byte c byte8 =
    let c0 = c ^: uresize byte8 16 in
    crc_step (crc_step (crc_step (crc_step (crc_step (crc_step (crc_step (crc_step c0))))))) in

  Always.(compile [
    stalled <-- gnd;
    (if fetch_phases <= 2
     then fetch_phase <-- (~: (fetch_phase.value))
     else fetch_phase <-- (mux2 (fetch_phase.value ==:. exec_phase)
                                 (zero pw) (fetch_phase.value +:. 1)));
    if_ (fetch_phase.value ==:. exec_phase) [
    if_ (opcode ==:. op_load)
      [ shifter <-- uresize operand 32
      ; pc <-- pc.value +:. 1 ]
    @@ elif (opcode ==:. op_set)
      [ if_ is_cfg
          (* cfg0 = shift direction (operand<>0 => MSB-first), cfg1 = frame width
             (low 6 bits; 0 means 8). Matches emu.ml SET-when-cfg. *)
          [ if_ (pin ==:. 0) [ msb_first <-- (operand <>:. 0) ] []
          ; if_ (pin ==:. 1) [ shiftw <-- select operand 5 0 ] []
          ; pc <-- pc.value +:. 1 ]
          [ if_ q_ready
              [ q_write <-- vdd
              ; q_delta <-- operand
              ; q_pin   <-- pin
              ; q_value <-- value
              ; q_chain <-- chain
              ; now     <-- now.value +: uresize operand 32
              ; pc      <-- pc.value +:. 1 ]
              [ stalled <-- vdd ] ] ]
    @@ elif (opcode ==:. op_shift)
      [ if_ q_ready
          [ q_write <-- vdd
          ; q_delta <-- operand
          ; q_pin   <-- pin
          ; q_value <-- uresize shift_out 2
          ; q_chain <-- chain
          ; shifter <-- shifter_next
          ; now     <-- now.value +: uresize operand 32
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
    @@ elif (opcode ==:. op_setm)
      (* SETM family (A2 OUTPUT + A3 SAMPLE/TSTAMP), kind = flags[5:4].
         - TSTAMP (10): does not queue; arms the edge-capture unit (watch = operand
           one-hot pin, edge = flags[0]) and continues. `now` unchanged.
         - OUTPUT (00): A2 atomic masked write at the current cursor; `now` unchanged.
         - SAMPLE (01): advance `now` by the staged delay (accumulator low 16) and
           queue a sample appointment; pe_soc keys it at seq_now + delay and, on fire,
           captures pin_in & mask into the RX path. *)
      [ if_ (setm_kind ==:. 2)
          [ q_arm   <-- vdd
          ; q_watch <-- operand
          ; q_edge  <-- level
          ; pc      <-- pc.value +:. 1 ]
        @@ elif (setm_kind ==:. 3)       (* RXLD: RX head -> accumulator, pop the FIFO *)
          [ shifter    <-- uresize rx_data 32
          ; rx_pop_req <-- vdd
          ; pc         <-- pc.value +:. 1 ]
        @@ [ if_ q_ready
               [ q_write   <-- vdd
               ; q_is_setm <-- vdd
               ; q_mask    <-- operand
               ; q_mode    <-- value
               ; q_kind    <-- setm_kind
               ; if_ (setm_kind ==:. 1)
                   [ now <-- now.value +: uresize (select shifter.value 15 0) 32 ] []
               ; pc <-- pc.value +:. 1 ]
               [ stalled <-- vdd ] ] ]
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
    @@ elif (opcode ==:. op_crc)
      (* CRC verb: value (flags[1:0]) = 0 INIT, 1 FEED (fold shifter[7:0]), 2 READ
         (accumulator <- crc ^ 0xFFFF). Off the fire path; no time/queue effect. *)
      [ if_ (value ==:. 0)
          [ crc <-- of_int ~width:16 0xFFFF ]
          @@ elif (value ==:. 1)
            [ crc <-- crc_feed_byte crc.value (select shifter.value 7 0) ]
          @@ [ shifter <-- uresize (crc.value ^: of_int ~width:16 0xFFFF) 32 ]
      ; pc <-- pc.value +:. 1 ]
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
    ; output "q_is_setm" q_is_setm.value
    ; output "q_mask" q_mask.value
    ; output "q_mode" q_mode.value
    ; output "q_kind" q_kind.value
    ; output "q_arm" q_arm.value
    ; output "q_watch" q_watch.value
    ; output "q_edge" q_edge.value
    ; output "rx_pop_req" rx_pop_req.value
    ; output "stalled" stalled.value
    ; output "shifter" shifter.value ]
