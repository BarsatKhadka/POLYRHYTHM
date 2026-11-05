(* cert_examples_test.ml -- checklist item D5: the CERTIFIED EXAMPLE LIBRARY.

   D5 has two halves, and an example only counts if it passes BOTH:
     (1) the schedulability certifier -- the program statically discharges A2
         (e[k] <= f[k], every appointment produced by its deadline) using the
         sequencer's real timing (two-phase fetch = 2 clocks / instruction), so
         the timely-delivery theorem's runway assumption is met; and
     (2) its independent oracle -- the program, run on Emu.run, decodes back to
         the value it was built from, so the example is functionally correct.

   One example firmware per protocol CLASS: async framing (UART), clocked (SPI),
   pulse-width (WS2812, servo PWM), pulse-period (1-Wire, SENT), pulse-distance
   (IR-NEC), level-coded bit-stream (CAN). Each is GENERATED from the one Isa
   (adapting the generators from test/breadth + test/breadth2) and decoded by an
   oracle written independently of the generator.

   The certify / trace logic below is copied from test/schedcert/schedcert.ml (per
   D5: this is the standalone certified-example library, it does not import that
   tool). *)

open Isa

let fails = ref 0
let check name c = Printf.printf "  [%s] %s\n" (if c then "PASS" else "FAIL") name; if not c then incr fails

(* ======================================================================== *)
(* schedulability certifier -- copied from test/schedcert/schedcert.ml      *)
(* ======================================================================== *)

let cpi = 2   (* clocks per instruction: two-phase fetch *)

(* walk the program following real control flow; return (e,f) per appointment and
   whether a WAITPIN was hit (timing becomes input-dependent past that point). *)
let trace prog =
  let pc = ref 0 and now = ref 0 and steps = ref 0 and ca = ref 0 and cb = ref 0 in
  let emits = ref [] and reactive = ref false and guard = ref 0 in
  (try
     while !guard < 1_000_000 do
       incr guard;
       if !pc < 0 || !pc >= Array.length prog then raise Exit;
       let i = prog.(!pc) in
       incr steps;                               (* one instruction executed *)
       (match i.op with
        | LOAD -> incr pc
        | CRC -> incr pc
        | SET when is_cfg i -> incr pc
        | SET | SHIFT ->
          emits := (!steps, !now) :: !emits;      (* (exec-step, fire-time) *)
          now := !now + i.operand; incr pc
        | SETC -> (if ctr_sel i = 1 then cb else ca) := i.operand; incr pc
        | BRNZ ->
          let sel = ctr_sel i in
          let c = if sel = 1 then !cb else !ca in
          if c = 0 then incr pc
          else ((if sel = 1 then cb := c - 1 else ca := c - 1); pc := i.operand)
        | BRPIN -> incr pc                        (* static: fall through *)
        | SETM ->
          (* A2 atomic multi-pin write: zero-delay appointment at the current
             fire-time cursor (operand is the mask, not a delay), [now] unchanged. *)
          emits := (!steps, !now) :: !emits; incr pc
        | WAITPIN -> reactive := true; raise Exit)
     done
   with Exit -> ());
  (List.rev !emits, !reactive)

(* certify A2 for a program; returns (ok, min_slack, reactive, offending) *)
let certify prog =
  let emits, reactive = trace prog in
  match emits with
  | [] -> (true, max_int, reactive, None)
  | (s0, f0) :: rest ->
    (* k=0 is the anchor (e=f=0 by construction); the real constraints are k>=1 *)
    let worst = ref max_int and bad = ref None in
    List.iter (fun (s, f) ->
        let e = cpi * (s - s0) in       (* clocks since first enqueue *)
        let deadline = f - f0 in        (* ticks since first enqueue (tb starts 0) *)
        let slack = deadline - e in
        if slack < !worst then worst := slack;
        if slack < 0 && !bad = None then bad := Some (e, deadline)) rest;
    let worst = if rest = [] then max_int else !worst in
    (worst >= 0, worst, reactive, !bad)

(* ======================================================================== *)
(* shared oracle helpers (adapted from test/breadth + test/breadth2)        *)
(* ======================================================================== *)

let run p = (Emu.run p).Emu.events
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

(* sample a clocked (data,clk) line on rising clk edges, n bits *)
let sample_at events ~clk ~clk_idle ~data ~n ~msb =
  let bits = List.map (fun tr -> if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:data ~t:tr) then 1 else 0)
      (take n (rising events ~pin:clk ~idle:clk_idle)) in
  if msb then List.fold_left (fun b x -> (b lsl 1) lor x) 0 bits
  else fst (List.fold_left (fun (b,k) x -> (b lor (x lsl k), k+1)) (0,0) bits)

(* width of the FIRST segment of each H/L (or L/H) pair: e[2k+1]-e[2k] *)
let first_widths events ~pin ~n =
  let e = pin_arr events ~pin in List.init n (fun k -> e.(2*k+1).Emu.t - e.(2*k).Emu.t)
(* width of the SECOND segment of each pair: e[2k+2]-e[2k+1] *)
let second_widths events ~pin ~n =
  let e = pin_arr events ~pin in List.init n (fun k -> e.(2*k+2).Emu.t - e.(2*k+1).Emu.t)

(* 8N1 async-UART sampler: start bit = first falling edge, 8 data LSB-first *)
let dec_uart_byte events ~pin ~bp =
  match falling events ~pin ~idle:Emu.L1 with
  | t0 :: _ ->
    let b = ref 0 in
    for k = 0 to 7 do
      if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin ~t:(t0 + bp*(k+1) + bp/2)) then b := !b lor (1 lsl k)
    done; !b
  | [] -> -1

(* ======================================================================== *)
(* the example firmwares -- one per protocol class, each generator + oracle *)
(* ======================================================================== *)

(* 1. UART 8N1 (async framing): start + 8 data LSB-first + stop, looped shift *)
let uart_tx = 0 and uart_bp = 434
let uart_prog v =
  [| load v; setc ~counter:0 7;
     set ~pin:uart_tx ~delay:uart_bp Low;         (* start bit *)
     shift ~pin:uart_tx ~delay:uart_bp ();        (* 8 data bits, LSB-first *)
     brnz ~counter:0 ~target:3;
     set ~pin:uart_tx ~delay:uart_bp High |]      (* stop bit *)
let dec_uart e = dec_uart_byte e ~pin:uart_tx ~bp:uart_bp

(* 2. SPI mode-0 (clocked): data shifted on p1, clock pulsed on p0, LSB-first *)
let spi_clk = 0 and spi_dat = 1 and spi_g = 10
let spi_prog v =
  [| load v; setc ~counter:0 7;
     shift ~pin:spi_dat ~delay:spi_g ();
     set ~pin:spi_clk ~delay:spi_g High;
     set ~pin:spi_clk ~delay:spi_g Low;
     brnz ~counter:0 ~target:2 |]
let dec_spi e = sample_at e ~clk:spi_clk ~clk_idle:Emu.L0 ~data:spi_dat ~n:8 ~msb:false

(* 3. WS2812 (pulse-width): high-time encodes the bit, MSB-first, unrolled *)
let ws = 0 and ws_h0 = 35 and ws_l0 = 80 and ws_h1 = 70 and ws_l1 = 60
let ws2812 byte = Array.of_list (List.concat_map (fun k ->
    let b = (byte lsr (7-k)) land 1 in
    [ set ~pin:ws ~delay:(if b=1 then ws_h1 else ws_h0) High;
      set ~pin:ws ~delay:(if b=1 then ws_l1 else ws_l0) Low ]) (List.init 8 Fun.id))
let dec_ws2812 e =
  List.fold_left (fun acc w -> (acc lsl 1) lor (if w >= (ws_h0+ws_h1)/2 then 1 else 0))
    0 (first_widths e ~pin:ws ~n:8)

(* 4. Servo PWM (pulse-width): one pulse whose high-width encodes the angle *)
let servo = 0
let servo_prog w = [| set ~pin:servo ~delay:w High; set ~pin:servo ~delay:(20000 - w) Low |]
let dec_servo e = List.hd (first_widths e ~pin:servo ~n:1)

(* 5. 1-Wire write slots (pulse-period): per bit a fixed slot, low-time encodes
   the value (short low = 1, long low = 0), LSB-first, unrolled *)
let ow = 0 and ow_slot = 70 and ow_low1 = 6 and ow_low0 = 60
let onewire byte = Array.of_list (List.concat_map (fun k ->
    let b = (byte lsr k) land 1 in
    let lo = if b = 1 then ow_low1 else ow_low0 in
    [ set ~pin:ow ~delay:lo Low; set ~pin:ow ~delay:(ow_slot - lo) High ]) (List.init 8 Fun.id))
let dec_onewire e =
  let lows = first_widths e ~pin:ow ~n:8 in     (* low-time of each slot *)
  fst (List.fold_left (fun (b,k) w -> ((if w <= (ow_low0+ow_low1)/2 then b lor (1 lsl k) else b), k+1)) (0,0) lows)

(* 6. SENT (SAE J2716, pulse-period): nibble value = (period in ticks) - 12 *)
let sent = 0 and sent_low = 5
let sent_nibble v = [ set ~pin:sent ~delay:sent_low Low; set ~pin:sent ~delay:(12 + v - sent_low) High ]
let sent_frame nibs = Array.of_list (List.concat_map sent_nibble nibs @ [ set ~pin:sent ~delay:sent_low Low ])
let dec_sent events ~n =
  let fa = Array.of_list (falling events ~pin:sent ~idle:Emu.L1) in
  List.init n (fun k -> (fa.(k+1) - fa.(k)) - 12)

(* 7. IR NEC (pulse-distance): fixed mark then space; 0=short space, 1=long space *)
let ir = 0 and ir_mark = 6 and ir_s0 = 6 and ir_s1 = 17
let necbit byte = Array.of_list (List.concat_map (fun k ->
    let b = (byte lsr (7-k)) land 1 in
    [ set ~pin:ir ~delay:ir_mark High; set ~pin:ir ~delay:(if b=1 then ir_s1 else ir_s0) Low ]) (List.init 8 Fun.id)
  @ [ set ~pin:ir ~delay:ir_mark High ])
let dec_nec e =
  List.fold_left (fun acc w -> (acc lsl 1) lor (if w >= (ir_s0+ir_s1)/2 then 1 else 0))
    0 (second_widths e ~pin:ir ~n:8)

(* 8. CAN bit-stream (level-coded): dominant=0 / recessive=1, sampled at centres *)
let can = 0 and canp = 20
let can_prog bits n = Array.of_list (List.map (fun b -> set ~pin:can ~delay:canp (if b=1 then High else Low))
    (List.init n (fun i -> (bits lsr (n-1-i)) land 1)))
let dec_can e n =
  let b = ref 0 in
  for k = 0 to n-1 do
    if Emu.is_high (Emu.level_at e ~idle:Emu.L1 ~pin:can ~t:(k*canp + canp/2)) then b := !b lor (1 lsl (n-1-k))
  done; !b

(* ======================================================================== *)
(* runner: certify + oracle round-trip for each example, then a table       *)
(* ======================================================================== *)

let slack_s slack = if slack = max_int then "n/a" else string_of_int slack ^ " clk"

(* name, class, program, round-trip bool (decoded = expected) *)
let rows = ref []
let example ~name ~cls prog ~roundtrip =
  let ok, slack, reactive, bad = certify prog in
  (match bad with
   | Some (e, d) -> Printf.printf "    A2 VIOLATED: appointment produced at clock %d but deadline is tick %d\n" e d
   | None -> ());
  check (Printf.sprintf "%-8s certified: A2 holds (worst-case runway slack = %s)%s"
           name (slack_s slack) (if reactive then " (reactive)" else "")) (ok && not reactive);
  check (Printf.sprintf "%-8s oracle round-trip" name) roundtrip;
  rows := (name, cls, slack, ok && not reactive, roundtrip) :: !rows

let () =
  Printf.printf "=== D5: certified example library -- every protocol class has a firmware that passes the certifier AND its oracle ===\n";

  example ~name:"UART" ~cls:"async-framing"
    (uart_prog 0x55) ~roundtrip:(dec_uart (run (uart_prog 0x55)) = 0x55);

  example ~name:"SPI" ~cls:"clocked"
    (spi_prog 0xB4) ~roundtrip:(dec_spi (run (spi_prog 0xB4)) = 0xB4);

  example ~name:"WS2812" ~cls:"pulse-width"
    (ws2812 0x93) ~roundtrip:(dec_ws2812 (run (ws2812 0x93)) = 0x93);

  example ~name:"Servo" ~cls:"pulse-width"
    (servo_prog 1500) ~roundtrip:(dec_servo (run (servo_prog 1500)) = 1500);

  example ~name:"1-Wire" ~cls:"pulse-period"
    (onewire 0x6A) ~roundtrip:(dec_onewire (run (onewire 0x6A)) = 0x6A);

  example ~name:"SENT" ~cls:"pulse-period"
    (sent_frame [10;5]) ~roundtrip:(dec_sent (run (sent_frame [10;5])) ~n:2 = [10;5]);

  example ~name:"IR-NEC" ~cls:"pulse-distance"
    (necbit 0x5C) ~roundtrip:(dec_nec (run (necbit 0x5C)) = 0x5C);

  example ~name:"CAN" ~cls:"level-coded"
    (can_prog 0x2A9 11) ~roundtrip:(dec_can (run (can_prog 0x2A9 11)) 11 = 0x2A9);

  (* ---- the D5 table ---- *)
  let rows = List.rev !rows in
  Printf.printf "\n  protocol | class          | certified (slack)   | oracle round-trip\n";
  Printf.printf   "  ---------+----------------+---------------------+------------------\n";
  List.iter (fun (name, cls, slack, cert_ok, rt) ->
      Printf.printf "  %-8s | %-14s | %-19s | %s\n"
        name cls
        (if cert_ok then "PASS (" ^ slack_s slack ^ ")" else "FAIL")
        (if rt then "PASS" else "FAIL")) rows;

  let n = List.length rows in
  let both = List.length (List.filter (fun (_,_,_,c,r) -> c && r) rows) in
  Printf.printf "\n  %d/%d examples are BOTH certified and oracle-passing.\n" both n;
  if !fails = 0 then
    Printf.printf "cert_examples: D5 met -- %d protocol classes (UART, SPI, WS2812, Servo, 1-Wire, SENT, IR-NEC, CAN) each have a firmware that statically discharges A2 and round-trips through an independent oracle.\n" n
  else (Printf.eprintf "cert_examples: %d FAILED\n" !fails; exit 1)
