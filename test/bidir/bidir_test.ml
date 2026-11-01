(* bidir_test.ml -- the SIGNATURE result: PE-Chip's one ISA generates an
   emitter (firmware) and a recognizer (decoder) that are a PROVABLY-INVERSE
   pair, with a unique-waveform (non-malleability) guarantee -- checked
   EXHAUSTIVELY over each protocol's complete payload domain (not sampled).

   For every protocol P and every payload x in its domain D we establish:
     (1) invertibility / left-inverse:   decode_P (emit_P x) = x        for all x in D
     (2) unique waveform / injectivity:  x <> y  =>  emit_P x <> emit_P y  for all x,y in D
   Together, over the whole of D, emit_P is a bijection onto its waveform image and
   decode_P exactly inverts it. This is the property no output-only timed-I/O engine
   (ARTIQ RTIO, XMOS timed ports, GPIOCP, Timing-Accurate GPIO) establishes: they
   emit, they do not carry a proven recognizer that is the emitter's inverse.

   Lineage: Nail (OSDI'14) -- parser as the generator's inverse; EverParse/Narcissus
   -- round-trip + non-malleability proofs; Boomerang/quotient lenses -- GetPut/PutGet.
   Here the "modulo" equivalence is exact waveform equality (no timing tolerance needed
   because the appointment schedule is the canonical form). *)

open Isa

let fails = ref 0
let g = 10
let run p = (Emu.run p).Emu.events
let pin_arr events ~pin = Array.of_list (List.filter (fun (e : Emu.event) -> e.pin = pin) events)
let take n l = let rec go k = function x :: tl when k > 0 -> x :: go (k-1) tl | _ -> [] in go n l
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
let sample_at events ~clk ~clk_idle ~data ~n ~msb =
  let bits = List.map (fun tr -> if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:data ~t:tr) then 1 else 0)
      (take n (rising events ~pin:clk ~idle:clk_idle)) in
  if msb then List.fold_left (fun b x -> (b lsl 1) lor x) 0 bits
  else fst (List.fold_left (fun (b,k) x -> (b lor (x lsl k), k+1)) (0,0) bits)
let high_widths events ~pin ~n = let e = pin_arr events ~pin in List.init n (fun k -> e.(2*k+1).Emu.t - e.(2*k).Emu.t)
let low_widths events ~pin ~n = let e = pin_arr events ~pin in List.init n (fun k -> e.(2*k+2).Emu.t - e.(2*k+1).Emu.t)

(* ---- protocols (generator + independent decoder), from the verified breadth set ---- *)

(* SWD: clocked, LSB-first, 8 bits *)
let swclk = 0 and swdio = 1
let swd b = [| load b; setc ~counter:0 7; shift ~pin:swdio ~delay:g (); set ~pin:swclk ~delay:g High; set ~pin:swclk ~delay:g Low; brnz ~counter:0 ~target:1 |]
let dec_swd e = sample_at e ~clk:swclk ~clk_idle:Emu.L0 ~data:swdio ~n:8 ~msb:false

(* 9-bit UART / Modbus framing *)
let tx = 0 and p9 = 100
let uart9 v = [| set_cfg ~reg:Emu.cfg_shiftwidth 9; load v; setc ~counter:0 8; set ~pin:tx ~delay:p9 Low; shift ~pin:tx ~delay:p9 (); brnz ~counter:0 ~target:4; set ~pin:tx ~delay:p9 High |]
let dec_uart9 events =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = tx) events in
  let rec ff prev = function [] -> None | (e : Emu.event)::tl -> if Emu.is_high prev && not (Emu.is_high e.v) then Some e.t else ff e.v tl in
  match ff Emu.L1 evs with None -> -1 | Some t0 ->
    let b = ref 0 in for k = 0 to 8 do if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:tx ~t:(t0 + p9*(k+1) + p9/2)) then b := !b lor (1 lsl k) done; !b

(* DShot: 16 bits, high-time encodes the bit *)
let ds = 0 and ds_h0 = 6 and ds_l0 = 10 and ds_h1 = 12 and ds_l1 = 4
let dshot v = Array.of_list (List.concat_map (fun k ->
  let b = (v lsr (15-k)) land 1 in
  [ set ~pin:ds ~delay:(if b=1 then ds_h1 else ds_h0) High; set ~pin:ds ~delay:(if b=1 then ds_l1 else ds_l0) Low ]) (List.init 16 Fun.id))
let dec_dshot e = List.fold_left (fun acc w -> (acc lsl 1) lor (if w >= (ds_h0+ds_h1)/2 then 1 else 0)) 0 (high_widths e ~pin:ds ~n:16)

(* CAN bit-stream, 11 bits, sampled at bit centres *)
let can = 0 and canp = 20
let can_prog bits n = Array.of_list (List.map (fun b -> set ~pin:can ~delay:canp (if b=1 then High else Low)) (List.init n (fun i -> (bits lsr (n-1-i)) land 1)))
let dec_can e n = let b = ref 0 in for k = 0 to n-1 do if Emu.is_high (Emu.level_at e ~idle:Emu.L1 ~pin:can ~t:(k*canp + canp/2)) then b := !b lor (1 lsl (n-1-k)) done; !b

(* SENT (SAE J2716): pulse-period, nibble = period-12 *)
let sent = 0 and sent_low = 5
let sent_nibble v = [ set ~pin:sent ~delay:sent_low Low; set ~pin:sent ~delay:(12 + v - sent_low) High ]
let sent_frame nibs = Array.of_list (List.concat_map sent_nibble nibs @ [ set ~pin:sent ~delay:sent_low Low ])
let dec_sent events ~n = let fa = Array.of_list (falling events ~pin:sent ~idle:Emu.L1) in List.init n (fun k -> (fa.(k+1) - fa.(k)) - 12)

(* WS2811: pulse-width, MSB-first, 8 bits *)
let w11 = 0 and w11_h0 = 10 and w11_l0 = 40 and w11_h1 = 40 and w11_l1 = 10
let ws2811 byte = Array.of_list (List.concat_map (fun k ->
  let b = (byte lsr (7-k)) land 1 in
  [ set ~pin:w11 ~delay:(if b=1 then w11_h1 else w11_h0) High; set ~pin:w11 ~delay:(if b=1 then w11_l1 else w11_l0) Low ]) (List.init 8 Fun.id))
let dec_ws2811 e = List.fold_left (fun acc w -> (acc lsl 1) lor (if w >= (w11_h0+w11_h1)/2 then 1 else 0)) 0 (high_widths e ~pin:w11 ~n:8)

(* IR NEC: pulse-distance, 8 bits *)
let ir = 0 and ir_mark = 6 and ir_s0 = 6 and ir_s1 = 17
let necbit byte = Array.of_list (List.concat_map (fun k ->
  let b = (byte lsr (7-k)) land 1 in [ set ~pin:ir ~delay:ir_mark High; set ~pin:ir ~delay:(if b=1 then ir_s1 else ir_s0) Low ]) (List.init 8 Fun.id)
  @ [ set ~pin:ir ~delay:ir_mark High ])
let dec_nec e = List.fold_left (fun acc w -> (acc lsl 1) lor (if w >= (ir_s0+ir_s1)/2 then 1 else 0)) 0 (low_widths e ~pin:ir ~n:8)

(* Gray-code parallel bus, 4 bits *)
let gbus_lo = 0 and gbits = 4
let gray v = v lxor (v lsr 1)
let gray_bus v = Array.of_list (let g = gray v in List.init gbits (fun i -> set ~pin:(gbus_lo+i) ~delay:1 (if (g lsr i) land 1 = 1 then High else Low)))
let dec_gray_bus events =
  let g = ref 0 in for i = gbits-1 downto 0 do if Emu.is_high (Emu.level_at events ~idle:Emu.L0 ~pin:(gbus_lo+i) ~t:(gbits+2)) then g := !g lor (1 lsl i) done;
  let g = !g in g lxor (g lsr 1) lxor (g lsr 2) lxor (g lsr 3)

(* ---- registry: name, domain size, emit, decode ---- *)
type proto = { name : string; domain : int; emit : int -> Isa.t array; decode : Emu.event list -> int }
let protos = [
  { name = "SWD";    domain = 256;   emit = swd;    decode = dec_swd };
  { name = "UART9";  domain = 512;   emit = uart9;  decode = dec_uart9 };
  { name = "CAN11";  domain = 2048;  emit = (fun v -> can_prog v 11); decode = (fun e -> dec_can e 11) };
  { name = "SENT";   domain = 256;   emit = (fun v -> sent_frame [v lsr 4; v land 0xF]);
    decode = (fun e -> match dec_sent e ~n:2 with [hi;lo] -> (hi lsl 4) lor lo | _ -> -1) };
  { name = "WS2811"; domain = 256;   emit = ws2811; decode = dec_ws2811 };
  { name = "IR-NEC"; domain = 256;   emit = necbit; decode = dec_nec };
  { name = "Gray";   domain = 16;    emit = gray_bus; decode = dec_gray_bus };
  { name = "DShot";  domain = 65536; emit = dshot;  decode = dec_dshot };
]

let waveform_sig events = List.map (fun (e : Emu.event) -> (e.Emu.pin, e.Emu.t, e.Emu.v)) events

let () =
  Printf.printf "=== signature: provably-inverse emit/recognize + unique waveform (EXHAUSTIVE over full domain) ===\n";
  let total = ref 0 in
  List.iter (fun p ->
    let tbl : (((int * int * Emu.lvl) list), int) Hashtbl.t = Hashtbl.create (p.domain * 2) in
    let inv_ok = ref true and inj_ok = ref true in
    for x = 0 to p.domain - 1 do
      let w = run (p.emit x) in
      if p.decode w <> x then inv_ok := false;
      let s = waveform_sig w in
      (match Hashtbl.find_opt tbl s with
       | Some y when y <> x -> inj_ok := false
       | _ -> Hashtbl.replace tbl s x)
    done;
    total := !total + p.domain;
    let ok = !inv_ok && !inj_ok in
    if not ok then incr fails;
    Printf.printf "  [%s] %-7s domain=%-6d  invertible(decode.emit=id)=%-3s  unique-waveform(emit injective)=%-3s\n"
      (if ok then "PASS" else "FAIL") p.name p.domain (if !inv_ok then "yes" else "NO") (if !inj_ok then "yes" else "NO")
  ) protos;
  if !fails = 0 then
    Printf.printf "bidir: %d protocols, %d payloads checked EXHAUSTIVELY -- for every message, the recognizer exactly inverts the emitter and the waveform is unique (non-malleable).\n" (List.length protos) !total
  else (Printf.eprintf "bidir: %d protocol(s) FAILED\n" !fails; exit 1)
