(* breadth_test.ml -- the breadth blitz. Eight MORE protocols beyond
   UART/SPI/I2C/JTAG/PS2/WS2812/1-Wire(+sealed Manchester), each generated from
   the one ISA and decoded by an independent oracle. The point: via the
   appointment-ISA "factory", each new protocol is firmware + a decoder, so going
   wide is cheap -- out-breadthing hand-built entries.
   Protocol classes here: clocked (SWD), async-variant (9-bit/Modbus framing),
   pulse-width (Servo, IR-NEC, DShot, WS2811), level-coded (CAN bits), control
   (stepper step/dir). *)

open Isa

let fails = ref 0
let check name c = Printf.printf "  [%s] %s\n" (if c then "PASS" else "FAIL") name; if not c then incr fails
let run p = (Emu.run p).Emu.events
let g = 10
let pin_arr events ~pin = Array.of_list (List.filter (fun (e : Emu.event) -> e.pin = pin) events)
let rising events ~pin ~idle =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = pin) events in
  let acc = ref [] and prev = ref idle in
  List.iter (fun (e : Emu.event) -> if (not (Emu.is_high !prev)) && Emu.is_high e.v then acc := e.t :: !acc; prev := e.v) evs;
  List.rev !acc
let falling events ~pin ~idle =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = pin) events in
  let acc = ref [] and prev = ref idle in
  List.iter (fun (e : Emu.event) -> if Emu.is_high !prev && (not (Emu.is_high e.v)) then acc := e.t :: !acc; prev := e.v) evs;
  List.rev !acc
let take n l = let rec go k = function x :: tl when k > 0 -> x :: go (k-1) tl | _ -> [] in go n l
let sample_at events ~clk ~clk_idle ~data ~n ~msb =
  let bits = List.map (fun tr -> if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:data ~t:tr) then 1 else 0)
      (take n (rising events ~pin:clk ~idle:clk_idle)) in
  if msb then List.fold_left (fun b x -> (b lsl 1) lor x) 0 bits
  else fst (List.fold_left (fun (b,k) x -> (b lor (x lsl k), k+1)) (0,0) bits)
(* high-pulse widths for pulse-width codes (events are H,L,H,L,...) *)
let high_widths events ~pin ~n =
  let e = pin_arr events ~pin in List.init n (fun k -> e.(2*k+1).Emu.t - e.(2*k).Emu.t)
let low_widths events ~pin ~n =
  let e = pin_arr events ~pin in List.init n (fun k -> e.(2*k+2).Emu.t - e.(2*k+1).Emu.t)

(* 1. SWD: SWCLK + SWDIO, clocked shift, LSB-first *)
let swclk = 0 and swdio = 1
let swd b = [| load b; setc ~counter:0 7; shift ~pin:swdio ~delay:g (); set ~pin:swclk ~delay:g High; set ~pin:swclk ~delay:g Low; brnz ~counter:0 ~target:1 |]
let dec_swd e = sample_at e ~clk:swclk ~clk_idle:Emu.L0 ~data:swdio ~n:8 ~msb:false

(* 2. 9-bit UART / Modbus framing: start + 9 data (LSB) + stop *)
let tx = 0 and p9 = 100
let uart9 v = [| set_cfg ~reg:Emu.cfg_shiftwidth 9; load v; setc ~counter:0 8; set ~pin:tx ~delay:p9 Low; shift ~pin:tx ~delay:p9 (); brnz ~counter:0 ~target:4; set ~pin:tx ~delay:p9 High |]
let dec_uart9 events =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = tx) events in
  let rec ff prev = function [] -> None | (e : Emu.event)::tl -> if Emu.is_high prev && not (Emu.is_high e.v) then Some e.t else ff e.v tl in
  match ff Emu.L1 evs with None -> -1 | Some t0 ->
    let b = ref 0 in for k = 0 to 8 do if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:tx ~t:(t0 + p9*(k+1) + p9/2)) then b := !b lor (1 lsl k) done; !b

(* 3. Servo PWM: one pulse whose high-width encodes the angle *)
let servo = 0
let servo_prog w = [| set ~pin:servo ~delay:w High; set ~pin:servo ~delay:(20000 - w) Low |]
let dec_servo e = (high_widths e ~pin:servo ~n:1) |> List.hd

(* 4. IR NEC: per bit, fixed mark then space; 0=short space, 1=long space (pulse-distance) *)
let ir = 0 and ir_mark = 6 and ir_s0 = 6 and ir_s1 = 17
let necbit byte = Array.of_list (List.concat_map (fun k ->
  let b = (byte lsr (7-k)) land 1 in [ set ~pin:ir ~delay:ir_mark High; set ~pin:ir ~delay:(if b=1 then ir_s1 else ir_s0) Low ]) (List.init 8 Fun.id)
  @ [ set ~pin:ir ~delay:ir_mark High ])
let dec_nec e = List.fold_left (fun acc w -> (acc lsl 1) lor (if w >= (ir_s0+ir_s1)/2 then 1 else 0)) 0 (low_widths e ~pin:ir ~n:8)

(* 5. DShot: 16 bits, fixed bit period, high-time encodes the bit *)
let ds = 0 and ds_h0 = 6 and ds_l0 = 10 and ds_h1 = 12 and ds_l1 = 4
let dshot v = Array.of_list (List.concat_map (fun k ->
  let b = (v lsr (15-k)) land 1 in
  [ set ~pin:ds ~delay:(if b=1 then ds_h1 else ds_h0) High; set ~pin:ds ~delay:(if b=1 then ds_l1 else ds_l0) Low ]) (List.init 16 Fun.id))
let dec_dshot e = List.fold_left (fun acc w -> (acc lsl 1) lor (if w >= (ds_h0+ds_h1)/2 then 1 else 0)) 0 (high_widths e ~pin:ds ~n:16)

(* 6. CAN bit-stream (dominant=0 / recessive=1), sampled at bit centres *)
let can = 0 and canp = 20
let can_prog bits n = Array.of_list (List.map (fun b -> set ~pin:can ~delay:canp (if b=1 then High else Low)) (List.init n (fun i -> (bits lsr (n-1-i)) land 1)))
let dec_can e n = let b = ref 0 in for k = 0 to n-1 do if Emu.is_high (Emu.level_at e ~idle:Emu.L1 ~pin:can ~t:(k*canp + canp/2)) then b := !b lor (1 lsl (n-1-k)) done; !b

(* 7. Stepper: dir level + N step pulses *)
let step = 0 and dir = 1
let stepper nsteps d = Array.of_list (set ~pin:dir d :: List.concat_map (fun _ -> [ set ~pin:step ~delay:g High; set ~pin:step ~delay:g Low ]) (List.init nsteps Fun.id))
let dec_stepper e = List.length (rising e ~pin:step ~idle:Emu.L0)

(* 8. WS2811 (timing variant of WS2812): high-time encodes the bit, MSB-first *)
let w11 = 0 and w11_h0 = 10 and w11_l0 = 40 and w11_h1 = 40 and w11_l1 = 10
let ws2811 byte = Array.of_list (List.concat_map (fun k ->
  let b = (byte lsr (7-k)) land 1 in
  [ set ~pin:w11 ~delay:(if b=1 then w11_h1 else w11_h0) High; set ~pin:w11 ~delay:(if b=1 then w11_l1 else w11_l0) Low ]) (List.init 8 Fun.id))
let dec_ws2811 e = List.fold_left (fun acc w -> (acc lsl 1) lor (if w >= (w11_h0+w11_h1)/2 then 1 else 0)) 0 (high_widths e ~pin:w11 ~n:8)

(* ---- batch 2: eight more, chosen for distinct protocol CLASSES ---- *)

(* 9. SENT (SAE J2716): pulse-period code, nibble value = (period in ticks) - 12 *)
let sent = 0 and sent_low = 5
let sent_nibble v = [ set ~pin:sent ~delay:sent_low Low; set ~pin:sent ~delay:(12 + v - sent_low) High ]
let sent_frame nibs = Array.of_list (List.concat_map sent_nibble nibs @ [ set ~pin:sent ~delay:sent_low Low ])
let dec_sent events ~n =
  let fa = Array.of_list (falling events ~pin:sent ~idle:Emu.L1) in
  List.init n (fun k -> (fa.(k+1) - fa.(k)) - 12)

(* 10. Biphase-mark (S/PDIF / AES3): boundary transition every bit; a '1' adds a mid-bit transition *)
let bmc = 0 and bmc_h = 10
let bmc_frame bits =
  let lvl = ref Isa.Low in
  let flip () = lvl := (match !lvl with Isa.Low -> Isa.High | _ -> Isa.Low); !lvl in
  Array.of_list (
    List.concat_map (fun b ->
      if b = 1 then [ set ~pin:bmc ~delay:bmc_h (flip ()); set ~pin:bmc ~delay:bmc_h (flip ()) ]
      else [ set ~pin:bmc ~delay:(2*bmc_h) (flip ()) ]) bits
    @ [ set ~pin:bmc ~delay:bmc_h (flip ()) ])  (* closing boundary so last bit's interval is bounded *)
let dec_bmc events =
  let t = Array.map (fun (x : Emu.event) -> x.Emu.t) (pin_arr events ~pin:bmc) in
  let gaps = Array.to_list (Array.init (Array.length t - 1) (fun i -> t.(i+1) - t.(i))) in
  let rec go acc = function
    | g :: rest when g >= (3*bmc_h/2) -> go (0 :: acc) rest
    | _ :: _ :: rest -> go (1 :: acc) rest
    | _ -> List.rev acc
  in go [] gaps

(* 11. Gray-code parallel bus: 4 pins driven combinationally, decoded gray->binary *)
let gbus_lo = 0 and gbits = 4
let gray v = v lxor (v lsr 1)
let gray_bus v = Array.of_list (
  let g = gray v in
  List.init gbits (fun i -> set ~pin:(gbus_lo+i) ~delay:1 (if (g lsr i) land 1 = 1 then High else Low)))
let dec_gray_bus events =
  let g = ref 0 in
  for i = gbits-1 downto 0 do
    if Emu.is_high (Emu.level_at events ~idle:Emu.L0 ~pin:(gbus_lo+i) ~t:(gbits+2)) then g := !g lor (1 lsl i)
  done;
  let g = !g in g lxor (g lsr 1) lxor (g lsr 2) lxor (g lsr 3)

(* 12. Triac phase-dimmer: trigger pulse delayed from the zero-cross (t=0) *)
let triac = 0
let triac_prog phase = [| set ~pin:triac ~delay:phase Low; set ~pin:triac ~delay:5 High; set ~pin:triac ~delay:5 Low |]
let dec_triac e = List.hd (rising e ~pin:triac ~idle:Emu.L0)

(* 13. PWM duty-cycle (tach / analog-out), duty% recovered from high-time *)
let pwm = 0
let pwm_prog high total = [| set ~pin:pwm ~delay:high High; set ~pin:pwm ~delay:(total-high) Low; set ~pin:pwm ~delay:high High; set ~pin:pwm ~delay:(total-high) Low |]
let dec_pwm_duty e ~total = (List.hd (high_widths e ~pin:pwm ~n:1)) * 100 / total

(* 14. APA102 LED: clocked MSB-first with a leading start frame the decoder skips *)
let apa_clk = 0 and apa_data = 1
let apa_byte v =
  let bit b = [ set ~pin:apa_data ~delay:1 (if b=1 then High else Low); set ~pin:apa_clk ~delay:g High; set ~pin:apa_clk ~delay:g Low ] in
  Array.of_list (List.concat_map (fun _ -> bit 0) (List.init 8 Fun.id)
               @ List.concat_map (fun k -> bit ((v lsr (7-k)) land 1)) (List.init 8 Fun.id))
let dec_apa e =
  let data_edges = take 8 (List.filteri (fun i _ -> i >= 8) (rising e ~pin:apa_clk ~idle:Emu.L0)) in
  List.fold_left (fun acc tr -> (acc lsl 1) lor (if Emu.is_high (Emu.level_at e ~idle:Emu.L0 ~pin:apa_data ~t:tr) then 1 else 0)) 0 data_edges

(* 15. RC5 (IR, IEEE-Manchester): 1 = low->high half-bits, 0 = high->low *)
let rc5 = 0 and rcp = 10
let rc5_frame v nbits = Array.of_list (List.concat_map (fun k ->
  let b = (v lsr (nbits-1-k)) land 1 in
  if b=1 then [ set ~pin:rc5 ~delay:rcp Low; set ~pin:rc5 ~delay:rcp High ]
  else [ set ~pin:rc5 ~delay:rcp High; set ~pin:rc5 ~delay:rcp Low ]) (List.init nbits Fun.id))
let dec_rc5 events nbits =
  let b = ref 0 in
  for k=0 to nbits-1 do
    let t_second = k*2*rcp + rcp + rcp/2 in
    if Emu.is_high (Emu.level_at events ~idle:Emu.L0 ~pin:rc5 ~t:t_second) then b := !b lor (1 lsl (nbits-1-k))
  done; !b

(* 16. DMX512 framing: break (long low) + mark-after-break + UART byte (LSB) *)
let dmx = 0 and dp = 10
let dmx_byte v = Array.of_list (
  [ set ~pin:dmx ~delay:(dp*10) Low; set ~pin:dmx ~delay:dp High; set ~pin:dmx ~delay:dp Low ]
  @ List.concat_map (fun k -> [ set ~pin:dmx ~delay:dp (if (v lsr k) land 1=1 then High else Low) ]) (List.init 8 Fun.id)
  @ [ set ~pin:dmx ~delay:dp High ])
let dec_dmx events =
  match falling events ~pin:dmx ~idle:Emu.L1 with
  | _ :: t0 :: _ -> let b = ref 0 in
    for k=0 to 7 do if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:dmx ~t:(t0+dp*(k+1)+dp/2)) then b := !b lor (1 lsl k) done; !b
  | _ -> -1

let () =
  Printf.printf "=== breadth blitz: eight more protocols from the one ISA ===\n";
  check (Printf.sprintf "SWD     0x6A -> 0x%02X" (dec_swd (run (swd 0x6A)))) (dec_swd (run (swd 0x6A)) = 0x6A);
  check (Printf.sprintf "UART-9b 0x155 -> 0x%03X" (dec_uart9 (run (uart9 0x155)))) (dec_uart9 (run (uart9 0x155)) = 0x155);
  check (Printf.sprintf "Servo   1500 -> %d" (dec_servo (run (servo_prog 1500)))) (dec_servo (run (servo_prog 1500)) = 1500);
  check (Printf.sprintf "IR-NEC  0x5C -> 0x%02X" (dec_nec (run (necbit 0x5C)))) (dec_nec (run (necbit 0x5C)) = 0x5C);
  check (Printf.sprintf "DShot   0xABCD -> 0x%04X" (dec_dshot (run (dshot 0xABCD)))) (dec_dshot (run (dshot 0xABCD)) = 0xABCD);
  check (Printf.sprintf "CAN     0x2A9 -> 0x%03X" (dec_can (run (can_prog 0x2A9 11)) 11)) (dec_can (run (can_prog 0x2A9 11)) 11 = 0x2A9);
  check (Printf.sprintf "Stepper 7 pulses -> %d" (dec_stepper (run (stepper 7 High)))) (dec_stepper (run (stepper 7 High)) = 7);
  check (Printf.sprintf "WS2811  0x93 -> 0x%02X" (dec_ws2811 (run (ws2811 0x93)))) (dec_ws2811 (run (ws2811 0x93)) = 0x93);
  check (Printf.sprintf "SENT    0xA5 -> %s" (String.concat "," (List.map string_of_int (dec_sent (run (sent_frame [10;5])) ~n:2)))) (dec_sent (run (sent_frame [10;5])) ~n:2 = [10;5]);
  check (Printf.sprintf "BMC     [1;0;1;1;0] -> %s" (String.concat "" (List.map string_of_int (dec_bmc (run (bmc_frame [1;0;1;1;0])))))) (dec_bmc (run (bmc_frame [1;0;1;1;0])) = [1;0;1;1;0]);
  check (Printf.sprintf "Gray    0xB -> 0x%X" (dec_gray_bus (run (gray_bus 0xB)))) (dec_gray_bus (run (gray_bus 0xB)) = 0xB);
  check (Printf.sprintf "Triac   137 -> %d" (dec_triac (run (triac_prog 137)))) (dec_triac (run (triac_prog 137)) = 137);
  check (Printf.sprintf "PWM     30/100 -> %d%%" (dec_pwm_duty (run (pwm_prog 30 100)) ~total:100)) (dec_pwm_duty (run (pwm_prog 30 100)) ~total:100 = 30);
  check (Printf.sprintf "APA102  0xC7 -> 0x%02X" (dec_apa (run (apa_byte 0xC7)))) (dec_apa (run (apa_byte 0xC7)) = 0xC7);
  check (Printf.sprintf "RC5     0x2C6 (11b) -> 0x%03X" (dec_rc5 (run (rc5_frame 0x2C6 11)) 11)) (dec_rc5 (run (rc5_frame 0x2C6 11)) 11 = 0x2C6);
  check (Printf.sprintf "DMX512  0x5A -> 0x%02X" (dec_dmx (run (dmx_byte 0x5A)))) (dec_dmx (run (dmx_byte 0x5A)) = 0x5A);
  if !fails = 0 then Printf.printf "breadth: 16 protocols across 2 batches (SWD, 9b-UART, Servo, IR-NEC, DShot, CAN, Stepper, WS2811, SENT, BMC/SPDIF, Gray-bus, Triac, PWM, APA102, RC5, DMX512) all generated from the one ISA + independently decoded.\n"
  else (Printf.eprintf "breadth: %d FAILED\n" !fails; exit 1)
