(* gen_crc.ml -- gate-level CRC firmware generator for thread 3 of the submitted
   transceiver. The firmware computes USB CRC16 ON-CHIP via the CRC verb (opcode 8):
   INIT, then LOAD+FEED each descriptor byte, then READ (shifter <- crc ^ 0xFFFF), then
   serially SHIFT the low CRC bits out on pin5 (thread3 owned) LSB-first so they are
   PIN-OBSERVABLE, behind an idle-low + START=1 marker for self-sync. We model-self-check:
   the emu-emitted pin5 waveform, sampled exactly as the TB samples it, must equal an
   INDEPENDENT CRC16-USB reference computed here.

   Two firmwares, both <= 32 words (the per-thread slot):
   - crc_t3.hex  : 4 descriptor bytes, full 16-bit readout (1 INIT + 8 feed + 1 READ +
                   2 SET markers + 16 SHIFT + 2 park = 30). Full 16-bit CRC = 0x6367.
   - crc8_t3.hex : the EXACT 8-byte crc_cosim USB device descriptor (CRC = 0x7711), 13-bit
                   readout (1 INIT + 16 feed + 1 READ + 1 START + 13 SHIFT = 32, no park;
                   TB samples the first pass). Low 13 bits of 0x7711 = 0x1711. *)
open Isa

let drv  = 5
let bit_t = 8
let lead  = 8

let crc16_usb bytes =
  let crc = List.fold_left (fun crc b ->
    let crc = crc lxor (b land 0xff) in
    let r = ref crc in
    for _ = 0 to 7 do
      r := if !r land 1 = 1 then (!r lsr 1) lxor 0xA001 else !r lsr 1
    done; !r) 0xFFFF bytes in
  (crc lxor 0xFFFF) land 0xFFFF

(* build: feed [bytes], emit [nbits] CRC bits LSB-first. [park]=true appends a park loop
   (needs room); when false the program runs off the end (pc wraps) after the emit, which
   is fine because the TB samples the first pass. [start_only]=true emits a single START=1
   marker (no separate idle-low) to save a word. *)
let build bytes nbits ~park ~start_only =
  let prog = ref [] in let add i = prog := i :: !prog in
  add (crc ~mode:crc_init);
  List.iter (fun b -> add (load b); add (crc ~mode:crc_feed)) bytes;
  add (crc ~mode:crc_read);
  if not start_only then add (set ~delay:lead ~pin:drv Low);
  add (set ~delay:bit_t ~pin:drv High);               (* START = 1 *)
  for _ = 0 to nbits - 1 do add (shift ~delay:bit_t ~pin:drv ()) done;
  if park then (let p = List.length !prog in add (setc ~counter:0 1); add (brnz ~counter:0 ~target:p));
  Array.of_list (List.rev !prog)

let selfcheck prog nbits =
  let evs = (Emu.run ~max_steps:40000 prog).Emu.events in
  let lvl t = Emu.is_high (Emu.level_at evs ~idle:Emu.L0 ~pin:drv ~t) in
  let t_rise = ref (-1) in let prev = ref false in
  for t = 0 to 8000 do
    let h = lvl t in
    if h && not !prev && !t_rise < 0 then t_rise := t; prev := h
  done;
  if !t_rise < 0 then None
  else begin
    let v = ref 0 in
    for i = 0 to nbits - 1 do
      let tc = !t_rise + (bit_t * (3 + 2*i)) / 2 in
      if lvl tc then v := !v lor (1 lsl i)
    done;
    Some (!t_rise, !v)
  end

let emit dir name bytes nbits ~park ~start_only =
  let prog = build bytes nbits ~park ~start_only in
  let nwords = Array.length prog in
  let full = crc16_usb bytes in
  let mask = (1 lsl nbits) - 1 in
  let oc = open_out (Filename.concat dir (name ^ ".hex")) in
  Array.iter (fun i -> Printf.fprintf oc "%08x\n" (Isa.encode i)) prog;
  close_out oc;
  Printf.printf "  %-10s bytes=%d words=%d full-CRC16=0x%04X emit=%d bits exp(masked)=0x%04X"
    name (List.length bytes) nwords full nbits (full land mask);
  (match selfcheck prog nbits with
   | Some (tr, v) -> Printf.printf "  emu t_rise=%d recov=0x%04X [%s]\n" tr v
       (if v = (full land mask) then "OK" else "MISMATCH");
     if v <> (full land mask) then exit 1
   | None -> Printf.printf "  [FAIL no START]\n"; exit 1)

let () =
  let dir = if Array.length Sys.argv > 1 then Sys.argv.(1) else "." in
  Printf.printf "=== gate-level CRC firmware (thread3, on-chip CRC verb) ===\n";
  (* 4-byte, full 16-bit readout *)
  emit dir "crc_t3"  [0x12;0x01;0x10;0x01] 16 ~park:true ~start_only:false;
  (* the EXACT crc_cosim 8-byte USB device descriptor -> 0x7711, 13-bit readout *)
  emit dir "crc8_t3" [0x12;0x01;0x10;0x01;0x00;0x00;0x00;0x08] 13 ~park:false ~start_only:true
