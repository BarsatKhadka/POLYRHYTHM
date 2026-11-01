(* dsl_test.ml -- agreements 1 & 2 for the language, across the breadth of
   protocol *classes* expressed in the DSL: async (UART), clocked (SPI, JTAG),
   reactive (I2C clock-stretch), and pulse-width line codes (WS2812, 1-Wire).
   For each: compiling the DSL to the appointment ISA and running it on the
   emulator reproduces the DSL's own denotation (interp), and an independent
   decoder reads the intended byte back. (Manchester is additionally sealed in
   test/sealed.) *)

open Dsl

let fails = ref 0
let check name cond =
  Printf.printf "  [%s] %s\n" (if cond then "PASS" else "FAIL") name;
  if not cond then incr fails

let g = 10 and p = 434
let tx = 0 and sck = 1 and mosi = 2 and cs = 3 and sda = 4 and scl = 5
let tck = 6 and tdi = 7 and ws = 10 and ow = 11
let slave _pin _t = true

(* ---- shared waveform helpers ---- *)
let rising events ~pin ~idle =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = pin) events in
  let acc = ref [] and prev = ref idle in
  List.iter (fun (e : Emu.event) ->
      if (not (Emu.is_high !prev)) && Emu.is_high e.v then acc := e.t :: !acc; prev := e.v) evs;
  List.rev !acc
let take n l = let rec go k = function x::tl when k>0 -> x :: go (k-1) tl | _ -> [] in go n l
let sample ~msb events ~clk ~clk_idle ~data ~n =
  let bits = List.map (fun tr -> if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:data ~t:tr) then 1 else 0)
      (take n (rising events ~pin:clk ~idle:clk_idle)) in
  if msb then List.fold_left (fun b bit -> (b lsl 1) lor bit) 0 bits
  else List.fold_left (fun (b,k) bit -> (b lor (bit lsl k), k+1)) (0,0) bits |> fst
let pin_arr events ~pin = Array.of_list (List.filter (fun (e : Emu.event) -> e.pin = pin) events)
let pulse_decode events ~pin ~lsb ~hi ~thresh =
  (* each bit = two drives; classify by the width of the first (hi=true) or second half *)
  let e = pin_arr events ~pin in let b = ref 0 in
  for k = 0 to 7 do
    let w = e.(2*k+1).Emu.t - e.(2*k).Emu.t in
    let bit = if hi then (if w >= thresh then 1 else 0) else (if w <= thresh then 1 else 0) in
    if lsb then b := !b lor (bit lsl k) else b := (!b lsl 1) lor bit
  done; !b

let decode_uart events =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = tx) events in
  let rec ff prev = function [] -> None
    | (e : Emu.event)::tl -> if Emu.is_high prev && not (Emu.is_high e.v) then Some e.t else ff e.v tl in
  match ff Emu.L1 evs with None -> -1 | Some t0 ->
    let b = ref 0 in
    for k=0 to 7 do if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:tx ~t:(t0+p*(k+1)+p/2)) then b := !b lor (1 lsl k) done; !b

(* ---- protocols, in the DSL ---- *)
let uart b = [ Load_byte b; Drive(tx,Emu.L0,p); Loop(8,[Shift_out(tx,p)]); Drive(tx,Emu.L1,p) ]
let spi b = [ Config(Emu.cfg_shiftdir,1); Config(Emu.cfg_shiftwidth,8); Load_byte b;
  Drive(cs,Emu.L0,g); Loop(8,[Shift_out(mosi,g); Drive(sck,Emu.L1,g); Drive(sck,Emu.L0,g)]); Drive(cs,Emu.L1,g) ]
let i2c b = [ Config(Emu.cfg_shiftdir,1); Config(Emu.cfg_shiftwidth,8);
  Drive(sda,Emu.L1,0); Drive(scl,Emu.L1,0); Drive(sda,Emu.L0,g); Drive(scl,Emu.L0,g); Load_byte b;
  Loop(8,[Shift_out(sda,g); Drive(scl,Emu.L1,g); Wait(scl,1); Drive(scl,Emu.L0,g)]) ]
let jtag b = [ Config(Emu.cfg_shiftdir,0); Config(Emu.cfg_shiftwidth,8); Load_byte b;
  Loop(8,[Shift_out(tdi,g); Drive(tck,Emu.L1,g); Drive(tck,Emu.L0,g)]) ]
let ws2812 b = List.concat_map (fun k -> let bit=(b lsr (7-k)) land 1 in
  let th,tl = if bit=1 then 35,30 else 18,40 in [Drive(ws,Emu.L1,th); Drive(ws,Emu.L0,tl)]) (List.init 8 Fun.id)
let onewire b = List.concat_map (fun k -> let bit=(b lsr k) land 1 in
  let tlo,trel = if bit=1 then 6,64 else 60,10 in [Drive(ow,Emu.L0,tlo); Drive(ow,Emu.L1,trel)]) (List.init 8 Fun.id)

let agree name ?(input=fun _ _ -> true) prog decoded want =
  check (Printf.sprintf "%s: compile+run == interp" name)
    ((Emu.run ~input (compile prog)).Emu.events = interp ~input prog);
  let got = decoded (Emu.run ~input (compile prog)).Emu.events in
  check (Printf.sprintf "%s: decoded 0x%02X (want 0x%02X)" name got want) (got = want)

let () =
  Printf.printf "=== DSL as a language: breadth across protocol classes ===\n";
  agree "UART  " (uart 0x55) decode_uart 0x55;
  agree "SPI   " (spi 0xB4) (fun e -> sample ~msb:true e ~clk:sck ~clk_idle:Emu.L0 ~data:mosi ~n:8) 0xB4;
  agree "I2C   " ~input:slave (i2c (0x48 lsl 1)) (fun e -> (sample ~msb:true e ~clk:scl ~clk_idle:Emu.L1 ~data:sda ~n:8) lsr 1) 0x48;
  agree "JTAG  " (jtag 0x6A) (fun e -> sample ~msb:false e ~clk:tck ~clk_idle:Emu.L0 ~data:tdi ~n:8) 0x6A;
  agree "WS2812" (ws2812 0x6A) (fun e -> pulse_decode e ~pin:ws ~lsb:false ~hi:true ~thresh:((18+35)/2)) 0x6A;
  agree "1-Wire" (onewire 0x3C) (fun e -> pulse_decode e ~pin:ow ~lsb:true ~hi:false ~thresh:((6+60)/2)) 0x3C;
  if !fails = 0 then
    Printf.printf "dsl: SIX protocols across four classes (async/clocked/reactive/pulse-width) expressed as a LANGUAGE; compile==interp; all decode.\n"
  else (Printf.eprintf "dsl: %d FAILED\n" !fails; exit 1)
