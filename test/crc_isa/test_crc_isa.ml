(* test_crc_isa.ml -- the CRC verb (opcode 8) computes USB CRC16 ON-CHIP (model level).
   Program: INIT; for each descriptor byte {LOAD b; CRC FEED}; CRC READ; then SHIFT the
   16-bit result out LSB-first on pin0. Reconstruct from the emitted events and assert
   it equals the independently-known USB CRC16 of the descriptor = 0x7711. *)
open Isa

let desc = [0x12;0x01;0x10;0x01;0x00;0x00;0x00;0x08]

let prog =
  let p = ref [] in
  let add i = p := i :: !p in
  add (crc ~mode:crc_init);
  List.iter (fun b -> add (load b); add (crc ~mode:crc_feed)) desc;
  add (crc ~mode:crc_read);                 (* shifter <- crc16 = 0x7711 *)
  add (set_cfg ~reg:1 16);                   (* cfg_shiftwidth = 16 *)
  add (set_cfg ~reg:0 0);                    (* cfg_shiftdir = LSB-first *)
  for _ = 0 to 15 do add (shift ~delay:1 ~pin:0 ()) done;
  Array.of_list (List.rev !p)

let () =
  let r = Emu.run prog in
  (* collect pin0 emitted bits in time order (the 16 SHIFT events) *)
  let bits = List.filter_map (fun (e : Emu.event) ->
      if e.pin = 0 then Some (if Emu.is_high e.v then 1 else 0) else None) r.Emu.events in
  let bits = List.rev (List.rev bits) in          (* events are already in order *)
  let v = List.fold_left (fun (acc,i) b -> (acc lor (b lsl i), i+1)) (0,0)
            (List.filteri (fun i _ -> i < 16) bits) |> fst in
  Printf.printf "on-chip CRC16 (model) = 0x%04X (expected 0x7711)\n" v;
  if v = 0x7711 then print_endline "CRC_ISA MODEL: PASS -- the CRC verb computes USB CRC16 on-chip"
  else (print_endline "CRC_ISA MODEL: FAIL"; exit 1)
