(* protocols_test.ml -- breadth. Four more protocols beyond UART/SPI/I2C, each
   generated from the one ISA and decoded by an independent oracle:
     JTAG   (clocked shift, LSB-first)
     PS/2   (device frame: start + 8 data + odd parity + stop, sampled on clock)
     WS2812 (pulse-WIDTH coded bits -- the appointment model's precise timing)
     1-Wire (open-drain write slots, pulse-WIDTH coded)
   WS2812 and 1-Wire are unrolled for a constant payload (valid firmware); they
   show the engine placing edges at exact, data-dependent instants. *)

open Isa

let fails = ref 0
let check name cond =
  Printf.printf "  [%s] %s\n" (if cond then "PASS" else "FAIL") name;
  if not cond then incr fails

let g = 10
let pin_events events ~pin =
  Array.of_list (List.filter (fun (e : Emu.event) -> e.pin = pin) events)

let rising events ~pin ~idle =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = pin) events in
  let acc = ref [] and prev = ref idle in
  List.iter (fun (e : Emu.event) ->
      if (not (Emu.is_high !prev)) && Emu.is_high e.v then acc := e.t :: !acc;
      prev := e.v) evs;
  List.rev !acc

let falling events ~pin ~idle =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = pin) events in
  let acc = ref [] and prev = ref idle in
  List.iter (fun (e : Emu.event) ->
      if Emu.is_high !prev && not (Emu.is_high e.v) then acc := e.t :: !acc;
      prev := e.v) evs;
  List.rev !acc

(* ------------- JTAG: shift TDI on TCK, LSB-first ------------- *)
let tck = 6 and tdi = 7
let jtag byte =
  [| load byte; setc ~counter:0 7;
     shift ~pin:tdi ~delay:g ();            (* 2: loop *)
     set ~pin:tck ~delay:g High;
     set ~pin:tck ~delay:g Low;
     brnz ~counter:0 ~target:2 |]
let decode_jtag events =
  let edges = rising events ~pin:tck ~idle:Emu.L0 in
  let b = ref 0 and k = ref 0 in
  List.iter (fun t ->
      if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:tdi ~t) then b := !b lor (1 lsl !k);
      incr k) edges;
  !b

(* ------------- PS/2 device frame: start,8 data LSB,odd parity,stop ------------- *)
let ps2_clk = 9 and ps2_dat = 8
let ps2 byte =
  let data = List.init 8 (fun k -> (byte lsr k) land 1) in
  let pop = List.fold_left ( + ) 0 data in
  let parity = (pop land 1) lxor 1 in            (* odd parity *)
  let frame = (0 :: data) @ [ parity; 1 ] in
  let prog = List.concat_map (fun bit ->
      [ set ~pin:ps2_dat (if bit = 1 then High else Low);
        set ~pin:ps2_clk ~delay:g Low;           (* falling edge: host samples *)
        set ~pin:ps2_clk ~delay:g High ]) frame
  in
  Array.of_list prog
let decode_ps2 events =
  let edges = falling events ~pin:ps2_clk ~idle:Emu.L1 in
  let bits = List.map (fun t ->
      if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:ps2_dat ~t) then 1 else 0) edges in
  match bits with
  | _start :: rest ->
    let data = List.filteri (fun i _ -> i < 8) rest in
    List.fold_left (fun (acc, k) b -> (acc lor (b lsl k), k + 1)) (0, 0) data |> fst
  | [] -> -1

(* ------------- WS2812: pulse-width coded, MSB-first ------------- *)
let ws = 10
let ws_t0h = 18 and ws_t0l = 40 and ws_t1h = 35 and ws_t1l = 30
let ws2812 byte =
  let prog = List.concat_map (fun k ->
      let bit = (byte lsr (7 - k)) land 1 in       (* MSB-first *)
      let th, tl = if bit = 1 then ws_t1h, ws_t1l else ws_t0h, ws_t0l in
      [ set ~pin:ws ~delay:th High; set ~pin:ws ~delay:tl Low ])
      (List.init 8 Fun.id)
  in
  Array.of_list prog
let decode_ws2812 events =
  let e = pin_events events ~pin:ws in
  let b = ref 0 in
  for k = 0 to 7 do
    let high_w = e.(2 * k + 1).Emu.t - e.(2 * k).Emu.t in
    let bit = if high_w >= (ws_t0h + ws_t1h) / 2 then 1 else 0 in
    b := (!b lsl 1) lor bit                          (* MSB-first *)
  done;
  !b

(* ------------- 1-Wire: open-drain write slots, LSB-first ------------- *)
let ow = 11
let ow_low1 = 6 and ow_rel1 = 64 and ow_low0 = 60 and ow_rel0 = 10
let onewire byte =
  let prog = List.concat_map (fun k ->
      let bit = (byte lsr k) land 1 in               (* LSB-first *)
      let tlo, trel = if bit = 1 then ow_low1, ow_rel1 else ow_low0, ow_rel0 in
      [ set ~pin:ow ~delay:tlo Low; set ~pin:ow ~delay:trel High ])  (* High = release *)
      (List.init 8 Fun.id)
  in
  Array.of_list prog
let decode_onewire events =
  let e = pin_events events ~pin:ow in
  let b = ref 0 in
  for k = 0 to 7 do
    let low_w = e.(2 * k + 1).Emu.t - e.(2 * k).Emu.t in
    let bit = if low_w <= (ow_low1 + ow_low0) / 2 then 1 else 0 in
    b := !b lor (bit lsl k)                          (* LSB-first *)
  done;
  !b

let () =
  Printf.printf "=== breadth: four more protocols from the one ISA ===\n";
  let run p = (Emu.run p).Emu.events in
  let t_jtag = run (jtag 0x6A) in
  check (Printf.sprintf "JTAG   0x6A -> 0x%02X" (decode_jtag t_jtag)) (decode_jtag t_jtag = 0x6A);
  let t_ps2 = run (ps2 0xB7) in
  check (Printf.sprintf "PS/2   0xB7 -> 0x%02X" (decode_ps2 t_ps2)) (decode_ps2 t_ps2 = 0xB7);
  let t_ws = run (ws2812 0x6A) in
  check (Printf.sprintf "WS2812 0x6A -> 0x%02X (pulse-width)" (decode_ws2812 t_ws)) (decode_ws2812 t_ws = 0x6A);
  let t_ow = run (onewire 0x3C) in
  check (Printf.sprintf "1-Wire 0x3C -> 0x%02X (pulse-width, open-drain)" (decode_onewire t_ow)) (decode_onewire t_ow = 0x3C);
  if !fails = 0 then
    Printf.printf "protocols: JTAG, PS/2, WS2812, 1-Wire all generated and decoded. (+UART/SPI/I2C = 7 total)\n"
  else (Printf.eprintf "protocols: %d FAILED\n" !fails; exit 1)
