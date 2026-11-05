(* crc_cosim.ml -- the CRC verb computes USB CRC16 ON THE RTL SEQUENCER (Hardcaml
   Cyclesim), and the RTL agrees with the emulator. Same wiring as test/execsim.
   Program: INIT; {LOAD b; FEED}*8; READ; emit the 16-bit result LSB-first on pin0.
   Both engines must reconstruct 0x7711 (the independently-known USB CRC16). *)
open Isa
open Hardcaml

let desc = [0x12;0x01;0x10;0x01;0x00;0x00;0x00;0x08]
let prog =
  let p = ref [] in let add i = p := i :: !p in
  add (crc ~mode:crc_init);
  List.iter (fun b -> add (load b); add (crc ~mode:crc_feed)) desc;
  add (crc ~mode:crc_read);
  add (set_cfg ~reg:1 16); add (set_cfg ~reg:0 0);
  for _ = 0 to 15 do add (shift ~delay:1 ~pin:0 ()) done;
  Array.of_list (List.rev !p)
let rom = Array.map Isa.encode prog

(* --- RTL sequencer in Cyclesim --- *)
let sim = Cyclesim.create (Seq.create ())
let instr = Cyclesim.in_port sim "instr"
let qready = Cyclesim.in_port sim "q_ready"
let qempty = Cyclesim.in_port sim "q_empty"
let pin_in = Cyclesim.in_port sim "pin_in"
let clear  = Cyclesim.in_port sim "clear"
let pc_o = Cyclesim.out_port sim "pc"
let qw = Cyclesim.out_port ~clock_edge:Side.Before sim "q_write"
let qp = Cyclesim.out_port ~clock_edge:Side.Before sim "q_pin"
let qv = Cyclesim.out_port ~clock_edge:Side.Before sim "q_value"
let run_rtl () =
  qready := Bits.vdd; qempty := Bits.vdd; pin_in := Bits.of_int ~width:16 0;
  instr := Bits.of_int ~width:32 0;
  clear := Bits.vdd; Cyclesim.cycle sim; clear := Bits.gnd;
  let bits = ref [] and pc = ref 0 in
  (try for _ = 1 to 400 do
     if !pc >= Array.length rom then raise Exit;
     instr := Bits.of_int ~width:32 rom.(!pc);
     Cyclesim.cycle sim;
     if Bits.to_int !qw = 1 && Bits.to_int !qp = 0 then
       bits := (Bits.to_int !qv land 1) :: !bits;
     pc := Bits.to_int !pc_o
   done with Exit -> ());
  List.rev !bits

let recon bits = fst (List.fold_left (fun (a,i) b -> (a lor (b lsl i), i+1)) (0,0)
                        (List.filteri (fun i _ -> i<16) bits))

let () =
  let rtl_bits = run_rtl () in
  let r = Emu.run prog in
  let emu_bits = List.filter_map (fun (e:Emu.event) ->
      if e.pin=0 then Some (if Emu.is_high e.v then 1 else 0) else None) r.Emu.events in
  let rtl_v = recon rtl_bits and emu_v = recon emu_bits in
  Printf.printf "RTL CRC16 = 0x%04X  emu CRC16 = 0x%04X  (expected 0x7711)\n" rtl_v emu_v;
  if rtl_v = 0x7711 && emu_v = 0x7711 && rtl_v = emu_v then
    print_endline "CRC_COSIM: PASS -- RTL sequencer computes USB CRC16 on-chip, == emulator == 0x7711"
  else (print_endline "CRC_COSIM: FAIL"; exit 1)
