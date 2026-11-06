(* gen_crc.ml -- gate-level CRC firmware generator for thread 3 of the submitted
   transceiver. The firmware computes USB CRC16 ON-CHIP via the CRC verb (opcode 8):
   INIT, then LOAD+FEED each descriptor byte, then READ (shifter <- crc ^ 0xFFFF), then
   serially SHIFT the 16-bit CRC out on pin5 (thread3 owned) LSB-first so it is
   PIN-OBSERVABLE. A leading idle-low then a START=1 marker let the testbench self-sync.
   We model-self-check: the emu-emitted pin5 waveform, sampled exactly as the TB samples
   it, must equal an INDEPENDENT CRC16-USB reference computed here. 4 descriptor bytes
   (keeps the firmware <= 32 words: 1 INIT + 4*2 feed + 1 READ + 2 SET + 16 SHIFT + 2 park
   = 30). *)
open Isa

let desc = [0x12; 0x01; 0x10; 0x01]      (* first 4 USB device-descriptor bytes *)
let drv  = 5                              (* uo_out[5], thread3 owned *)
let bit_t = 8                             (* ticks per emitted bit *)
let lead  = 8

(* independent CRC16-USB reference: reflected poly 0xA001, init 0xFFFF, xorout 0xFFFF *)
let crc16_usb bytes =
  let crc = List.fold_left (fun crc b ->
    let crc = crc lxor (b land 0xff) in
    let r = ref crc in
    for _ = 0 to 7 do
      r := if !r land 1 = 1 then (!r lsr 1) lxor 0xA001 else !r lsr 1
    done; !r) 0xFFFF bytes in
  (crc lxor 0xFFFF) land 0xFFFF

let build () =
  let prog = ref [] in let add i = prog := i :: !prog in
  add (crc ~mode:crc_init);
  List.iter (fun b -> add (load b); add (crc ~mode:crc_feed)) desc;
  add (crc ~mode:crc_read);
  add (set ~delay:lead ~pin:drv Low);       (* idle low *)
  add (set ~delay:bit_t ~pin:drv High);      (* START = 1 marker *)
  for _ = 0 to 15 do add (shift ~delay:bit_t ~pin:drv ()) done;  (* 16 CRC bits LSB-first *)
  let park = List.length !prog in
  add (setc ~counter:0 1); add (brnz ~counter:0 ~target:park);
  Array.of_list (List.rev !prog)

(* sample pin5 exactly as the TB will: find the START rising edge, then bit i center at
   t_rise + (1.5 + i) * bit_t *)
let selfcheck prog =
  let evs = (Emu.run ~max_steps:20000 prog).Emu.events in
  let lvl t = Emu.is_high (Emu.level_at evs ~idle:Emu.L0 ~pin:drv ~t) in
  (* find start rising edge: first t where pin5 goes 0->1 *)
  let t_rise = ref (-1) in
  let prev = ref false in
  for t = 0 to 4000 do
    let h = lvl t in
    if h && not !prev && !t_rise < 0 then t_rise := t;
    prev := h
  done;
  if !t_rise < 0 then None
  else begin
    let v = ref 0 in
    for i = 0 to 15 do
      let tc = !t_rise + (bit_t * (3 + 2*i)) / 2 in   (* (1.5 + i)*bit_t *)
      if lvl tc then v := !v lor (1 lsl i)
    done;
    Some (!t_rise, !v)
  end

let () =
  let dir = if Array.length Sys.argv > 1 then Sys.argv.(1) else "." in
  let prog = build () in
  let nwords = Array.length prog in
  let expected = crc16_usb desc in
  let hexpath = Filename.concat dir "crc_t3.hex" in
  let oc = open_out hexpath in
  Array.iter (fun i -> Printf.fprintf oc "%08x\n" (Isa.encode i)) prog;
  close_out oc;
  Printf.printf "=== gate-level CRC firmware (thread3, on-chip CRC verb) ===\n";
  Printf.printf "  desc bytes: %s\n" (String.concat " " (List.map (Printf.sprintf "0x%02X") desc));
  Printf.printf "  independent CRC16-USB reference = 0x%04X\n" expected;
  Printf.printf "  firmware words = %d (<= 32: %b)\n" nwords (nwords <= 32);
  Printf.printf "  bit_t=%d lead=%d drv=pin%d\n" bit_t lead drv;
  (match selfcheck prog with
   | Some (tr, v) ->
     Printf.printf "  emu self-check: t_rise=%d recovered=0x%04X  [%s]\n" tr v
       (if v = expected then "OK -- emu emit matches independent CRC16" else "MISMATCH");
     if v <> expected then exit 1
   | None -> Printf.printf "  emu self-check: no START edge found [FAIL]\n"; exit 1)
