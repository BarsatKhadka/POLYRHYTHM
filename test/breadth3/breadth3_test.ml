(* breadth3_test.ml -- checklist item D4: a HOSTILE protocol set.

   These five were chosen specifically to STRESS the design's timing and
   expressiveness, not to be easy wins. Each is still generated from the one
   appointment-ISA (only Isa builders) and read back by an INDEPENDENT oracle
   that asserts a round-trip -- same discipline as test/breadth and
   test/breadth2.

   Why each is hostile:
     - DHT22   : single-wire, same line for start + 40 data bits, where the BIT
                 VALUE lives entirely in a high-pulse WIDTH (26us vs 70us) sitting
                 on top of a fixed 50us low. Tight width ratio, long frame.
     - Joybus  : N64/GameCube 1us bit cells where 0/1 is a LOW/HIGH SPLIT within
                 one cell (3:1 vs 1:3). The ratio -- not an absolute width -- is
                 what carries the bit.
     - SIRC    : Sony IR pulse-distance where a 2.4ms start precedes bits whose
                 MARK width (0.6ms vs 1.2ms) is the datum; space is constant.
     - HX711   : a count-of-clock-pulses protocol -- 24 data bits shifted on the
                 clock, then 1-3 EXTRA pulses whose COUNT selects the gain. The
                 decoder must both shift data AND count trailing edges.
     - TM1637  : I2C-shaped (data+clock, start/stop, byte+ACK) but NOT standard
                 I2C addressing; data sampled on clock edges, LSB-first.

   Real-world microsecond timings are scaled to integer tick units keeping the
   RATIOS that decode the bits (DHT/SIRC: 1us->1 tick; Joybus: 1us->10 ticks). *)

open Isa

let fails = ref 0
let check name c = Printf.printf "  [%s] %s\n" (if c then "PASS" else "FAIL") name; if not c then incr fails
let run p = (Emu.run p).Emu.events
let pin_arr events ~pin = Array.of_list (List.filter (fun (e : Emu.event) -> e.pin = pin) events)
let rising events ~pin ~idle =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = pin) events in
  let acc = ref [] and prev = ref idle in
  List.iter (fun (e : Emu.event) -> if (not (Emu.is_high !prev)) && Emu.is_high e.v then acc := e.t :: !acc; prev := e.v) evs;
  List.rev !acc
let take n l = let rec go k = function x :: tl when k > 0 -> x :: go (k-1) tl | _ -> [] in go n l
let bits_of ~n v = List.init n (fun i -> (v lsr (n-1-i)) land 1)   (* MSB-first *)
let show bits = String.concat "" (List.map string_of_int bits)

(* 1. DHT22 single-wire: host start pulse (long low) + sensor response, then 40
   bits; each bit = fixed ~50us low then a high whose WIDTH is the datum
   (26us = 0, 70us = 1). Idle high. The decoder measures each bit's high-time. *)
let dht = 0
let dht_start_low = 80 and dht_resp = 80 and dht_bit_low = 50 and dht_high0 = 26 and dht_high1 = 70
let dht22 bits = Array.of_list (
  (set ~pin:dht ~delay:dht_start_low Low
   :: set ~pin:dht ~delay:dht_resp High
   :: List.concat_map (fun b ->
        [ set ~pin:dht ~delay:dht_bit_low Low
        ; set ~pin:dht ~delay:(if b = 1 then dht_high1 else dht_high0) High ]) bits)
  @ [ set ~pin:dht ~delay:dht_bit_low Low ])  (* terminator so the last high is bounded *)
let dec_dht22 e n =
  let a = pin_arr e ~pin:dht in
  (* events: [0]=start-low [1]=resp-high, then per bit low@(2+2k) high@(3+2k) *)
  List.init n (fun k ->
      let hi = a.(4 + 2*k).Emu.t - a.(3 + 2*k).Emu.t in
      if hi >= (dht_high0 + dht_high1) / 2 then 1 else 0)

(* 2. N64/GameCube joybus: 1us bit cells, 0 = 3us low + 1us high, 1 = 1us low +
   3us high (scaled 1us -> 10 ticks). Idle high. The decoder measures the
   low/high split within each cell by its low-time. *)
let joy = 0
let joy_lo0 = 30 and joy_hi0 = 10 and joy_lo1 = 10 and joy_hi1 = 30
let joybus bits = Array.of_list (
  List.concat_map (fun b ->
      if b = 1 then [ set ~pin:joy ~delay:joy_lo1 Low; set ~pin:joy ~delay:joy_hi1 High ]
      else [ set ~pin:joy ~delay:joy_lo0 Low; set ~pin:joy ~delay:joy_hi0 High ]) bits)
let dec_joybus e n =
  let a = pin_arr e ~pin:joy in
  List.init n (fun k ->
      let lo = a.(2*k + 1).Emu.t - a.(2*k).Emu.t in
      if lo <= (joy_lo0 + joy_lo1) / 2 then 1 else 0)  (* short low = 1 *)

(* 3. Sony SIRC IR: 2.4ms start mark + 0.6ms space, then bits where the MARK
   width is the datum (1.2ms = 1, 0.6ms = 0) and the space is constant 0.6ms
   (scaled 1ms -> 10 ticks). Idle low (carrier off). Decoder measures mark. *)
let sirc = 0
let sirc_start = 24 and sirc_startspace = 6 and sirc_mark0 = 6 and sirc_mark1 = 12 and sirc_space = 6
let sirc_frame bits = Array.of_list (
  set ~pin:sirc ~delay:sirc_start High
  :: set ~pin:sirc ~delay:sirc_startspace Low
  :: List.concat_map (fun b ->
       [ set ~pin:sirc ~delay:(if b = 1 then sirc_mark1 else sirc_mark0) High
       ; set ~pin:sirc ~delay:sirc_space Low ]) bits)
let dec_sirc e n =
  let a = pin_arr e ~pin:sirc in
  (* events: [0]=start-mark [1]=start-space, then per bit mark@(2+2k) space@(3+2k) *)
  List.init n (fun k ->
      let mark = a.(3 + 2*k).Emu.t - a.(2 + 2*k).Emu.t in
      if mark >= (sirc_mark0 + sirc_mark1) / 2 then 1 else 0)

(* 4. HX711: DOUT goes low (data ready), then the host sends 24 clock pulses to
   shift 24 data bits (MSB-first), then 1-3 EXTRA pulses whose COUNT selects the
   gain for the next conversion. Decoder shifts on clock edges then counts the
   extra pulses. Clock idle low. *)
let hx_clk = 0 and hx_dat = 1 and hx_g = 5
let hx711 v gain_pulses =
  let bit b = [ set ~pin:hx_dat ~delay:1 (if b = 1 then High else Low)
              ; set ~pin:hx_clk ~delay:hx_g High
              ; set ~pin:hx_clk ~delay:hx_g Low ] in
  Array.of_list (
    (set ~pin:hx_dat ~delay:1 Low  (* DOUT low = conversion ready *)
     :: List.concat_map (fun k -> bit ((v lsr (23 - k)) land 1)) (List.init 24 Fun.id))
    @ List.concat_map (fun _ ->
        [ set ~pin:hx_clk ~delay:hx_g High; set ~pin:hx_clk ~delay:hx_g Low ])
        (List.init gain_pulses Fun.id))
let dec_hx711 e =
  let edges = rising e ~pin:hx_clk ~idle:Emu.L0 in
  let total = List.length edges in
  let v = List.fold_left
      (fun acc tr -> (acc lsl 1) lor (if Emu.is_high (Emu.level_at e ~idle:Emu.L0 ~pin:hx_dat ~t:tr) then 1 else 0))
      0 (take 24 edges) in
  (v, total - 24)

(* 5. TM1637: I2C-shaped two-wire (DIO + CLK) with start/stop + byte + ACK, but
   NO I2C addressing -- just a raw byte, LSB-first, data sampled on each rising
   clock edge. Both lines idle high. *)
let tm_clk = 0 and tm_dio = 1 and tm_g = 5
let tm1637 v =
  let bit b = [ set ~pin:tm_dio ~delay:1 (if b = 1 then High else Low)
              ; set ~pin:tm_clk ~delay:tm_g High
              ; set ~pin:tm_clk ~delay:tm_g Low ] in
  Array.of_list (
    (* start: DIO high->low while CLK high, then CLK low to begin bits *)
    [ set ~pin:tm_clk ~delay:1 High; set ~pin:tm_dio ~delay:1 High
    ; set ~pin:tm_dio ~delay:tm_g Low; set ~pin:tm_clk ~delay:tm_g Low ]
    @ List.concat_map (fun k -> bit ((v lsr k) land 1)) (List.init 8 Fun.id)
    (* ACK: device pulls DIO low for the 9th clock *)
    @ [ set ~pin:tm_dio ~delay:1 Low; set ~pin:tm_clk ~delay:tm_g High; set ~pin:tm_clk ~delay:tm_g Low
      (* stop: DIO low->high while CLK high *)
      ; set ~pin:tm_dio ~delay:1 Low; set ~pin:tm_clk ~delay:tm_g High; set ~pin:tm_dio ~delay:tm_g High ])
let dec_tm1637 e =
  let edges = take 8 (rising e ~pin:tm_clk ~idle:Emu.L1) in
  fst (List.fold_left
         (fun (b, k) tr ->
            (b lor ((if Emu.is_high (Emu.level_at e ~idle:Emu.L1 ~pin:tm_dio ~t:tr) then 1 else 0) lsl k), k + 1))
         (0, 0) edges)

let () =
  Printf.printf "=== breadth blitz, batch 3: a HOSTILE protocol set (D4) -- tight timing from the one ISA ===\n";
  (* DHT22: a full 40-bit frame (two 16-bit words + 8-bit checksum, MSB-first) *)
  let dht_bits = bits_of ~n:40 0x89ABCDEF12 in
  let got = dec_dht22 (run (dht22 dht_bits)) 40 in
  check (Printf.sprintf "DHT22   40-bit frame round-trip (hi-width 26/70)") (got = dht_bits);
  (* Joybus: a 9-bit N64 command frame *)
  let joy_bits = [1;0;0;1;1;0;1;0;1] in
  let got = dec_joybus (run (joybus joy_bits)) (List.length joy_bits) in
  check (Printf.sprintf "Joybus  [%s] -> [%s]" (show joy_bits) (show got)) (got = joy_bits);
  (* SIRC: a 12-bit Sony command *)
  let sirc_bits = bits_of ~n:12 0x5A3 in
  let got = dec_sirc (run (sirc_frame sirc_bits)) 12 in
  check (Printf.sprintf "SIRC    0x5A3 (12b) -> [%s]" (show got)) (got = sirc_bits);
  (* HX711: 24-bit sample + 2 extra pulses (gain 32 / channel B) *)
  let hx_v = 0xA5C3F0 and hx_gain = 2 in
  let (v, g) = dec_hx711 (run (hx711 hx_v hx_gain)) in
  check (Printf.sprintf "HX711   0x%06X +%dp -> 0x%06X +%dp" hx_v hx_gain v g) (v = hx_v && g = hx_gain);
  (* TM1637: a single display byte *)
  let tm_v = 0x6B in
  let got = dec_tm1637 (run (tm1637 tm_v)) in
  check (Printf.sprintf "TM1637  0x%02X -> 0x%02X" tm_v got) (got = tm_v);
  if !fails = 0 then
    Printf.printf "breadth3: 5 hostile protocols (DHT22, N64/GC joybus, Sony SIRC, HX711, TM1637) generated from the one ISA + independently decoded.\n"
  else (Printf.eprintf "breadth3: %d FAILED\n" !fails; exit 1)
