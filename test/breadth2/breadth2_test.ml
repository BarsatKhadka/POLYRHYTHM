(* breadth2_test.ml -- checklist item C7: push breadth past 40+ protocols.
   Nine MORE protocols beyond the sixteen in test/breadth, each GENERATED from
   the one appointment-ISA and decoded by an INDEPENDENT oracle, asserting a
   round-trip. Same discipline as breadth_test.ml: the generator uses only Isa
   builders (set/shift/setc/brnz/load...), runs on Emu.run, and a decoder written
   independently of the generator reads the resulting pin waveform back to bytes.

   Protocol classes added here:
     - framed async UART variants: LIN, MIDI, SDI-12 (7E1)
     - self-clocked / device-clocked: I2S, PS/2 (device drives clk+data)
     - line-coded with destuffing: CAN with bit-stuffing
     - pulse-position / dual-line: Wiegand (D0/D1), DMX512 receive framing
     - pulse-width-pair: DCC (short pair = 1, long pair = 0) *)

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
let falling events ~pin ~idle =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = pin) events in
  let acc = ref [] and prev = ref idle in
  List.iter (fun (e : Emu.event) -> if Emu.is_high !prev && (not (Emu.is_high e.v)) then acc := e.t :: !acc; prev := e.v) evs;
  List.rev !acc
let take n l = let rec go k = function x :: tl when k > 0 -> x :: go (k-1) tl | _ -> [] in go n l

(* ---- shared async-UART framing (8N1): start(0) + 8 data LSB-first + stop(1) ---- *)
let uart_byte ~pin ~bp v =
  (set ~pin ~delay:bp Low
   :: List.init 8 (fun k -> set ~pin ~delay:bp (if (v lsr k) land 1 = 1 then High else Low)))
  @ [ set ~pin ~delay:bp High ]
let dec_uart_byte events ~pin ~bp =
  match falling events ~pin ~idle:Emu.L1 with
  | t0 :: _ ->
    let b = ref 0 in
    for k = 0 to 7 do
      if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin ~t:(t0 + bp*(k+1) + bp/2)) then b := !b lor (1 lsl k)
    done; !b
  | [] -> -1

(* 1. LIN: break (13 bit-times low) + break delimiter + sync byte 0x55 + data byte *)
let lin = 0 and lp = 10
let lin_frame data = Array.of_list (
  set ~pin:lin ~delay:(lp*13) Low
  :: set ~pin:lin ~delay:lp High
  :: (uart_byte ~pin:lin ~bp:lp 0x55
      @ uart_byte ~pin:lin ~bp:lp data
      @ [ set ~pin:lin ~delay:lp High ]))
let dec_lin events =
  match falling events ~pin:lin ~idle:Emu.L1 with
  | tb :: _ ->
    let sample_byte t0 =
      let b = ref 0 in
      for k = 0 to 7 do
        if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:lin ~t:(t0 + lp*(k+1) + lp/2)) then b := !b lor (1 lsl k)
      done; !b in
    let sync = sample_byte (tb + 14*lp) in
    let data = sample_byte (tb + 24*lp) in
    if sync = 0x55 then data else -1
  | [] -> -1

(* 2. MIDI: a single 31250-baud UART byte (framing is plain 8N1) *)
let midi = 0 and midi_bp = 32
let midi_frame v = Array.of_list (
  (set ~pin:midi ~delay:midi_bp High :: uart_byte ~pin:midi ~bp:midi_bp v)
  @ [ set ~pin:midi ~delay:midi_bp High ])
let dec_midi e = dec_uart_byte e ~pin:midi ~bp:midi_bp

(* 3. SDI-12: 1200-baud 7E1 -- start(0) + 7 data LSB + even parity + stop(1) *)
let sdi = 0 and sdi_bp = 20
let even_parity7 v = let c = ref 0 in for k = 0 to 6 do c := !c + ((v lsr k) land 1) done; !c land 1
let sdi_frame v = Array.of_list (
  (set ~pin:sdi ~delay:sdi_bp High
   :: set ~pin:sdi ~delay:sdi_bp Low
   :: List.init 7 (fun k -> set ~pin:sdi ~delay:sdi_bp (if (v lsr k) land 1 = 1 then High else Low)))
  @ [ set ~pin:sdi ~delay:sdi_bp (if even_parity7 v = 1 then High else Low)
    ; set ~pin:sdi ~delay:sdi_bp High ])
let dec_sdi e =
  match falling e ~pin:sdi ~idle:Emu.L1 with
  | t0 :: _ ->
    let bit k = if Emu.is_high (Emu.level_at e ~idle:Emu.L1 ~pin:sdi ~t:(t0 + sdi_bp*(k+1) + sdi_bp/2)) then 1 else 0 in
    let v = ref 0 in
    for k = 0 to 6 do v := !v lor ((bit k) lsl k) done;
    if bit 7 = even_parity7 !v then !v else -1
  | [] -> -1

(* 4. I2S: bit clock + word select + data, 16-bit sample, MSB-first with the
   classic 1-BCLK delay after the word-select edge (decoder skips that slot) *)
let i2s_sck = 0 and i2s_ws = 1 and i2s_sd = 2 and i2s_g = 5
let i2s_frame sample =
  let bit b = [ set ~pin:i2s_sd ~delay:1 (if b = 1 then High else Low)
              ; set ~pin:i2s_sck ~delay:i2s_g High
              ; set ~pin:i2s_sck ~delay:i2s_g Low ] in
  Array.of_list (
    (set ~pin:i2s_ws ~delay:1 Low :: bit 0)          (* word-select = left, + 1-bit delay slot *)
    @ List.concat_map (fun k -> bit ((sample lsr (15 - k)) land 1)) (List.init 16 Fun.id))
let dec_i2s e =
  let edges = match rising e ~pin:i2s_sck ~idle:Emu.L0 with _ :: tl -> tl | [] -> [] in
  List.fold_left
    (fun acc tr -> (acc lsl 1) lor (if Emu.is_high (Emu.level_at e ~idle:Emu.L0 ~pin:i2s_sd ~t:tr) then 1 else 0))
    0 (take 16 edges)

(* 5. PS/2 device-to-host: device drives clock + data; frame = start(0) + 8 data
   LSB + odd parity + stop(1); host samples data on each falling clock edge *)
let ps2_clk = 0 and ps2_dat = 1 and ps2_g = 5
let odd_parity v = let c = ref 0 in for k = 0 to 7 do c := !c + ((v lsr k) land 1) done; if !c land 1 = 1 then 0 else 1
let ps2_frame v =
  let bit b = [ set ~pin:ps2_dat ~delay:1 (if b = 1 then High else Low)
              ; set ~pin:ps2_clk ~delay:ps2_g Low
              ; set ~pin:ps2_clk ~delay:ps2_g High ] in
  let bits = (0 :: List.init 8 (fun k -> (v lsr k) land 1)) @ [ odd_parity v; 1 ] in
  Array.of_list (
    (set ~pin:ps2_clk ~delay:ps2_g High :: set ~pin:ps2_dat ~delay:1 High :: [])
    @ List.concat_map bit bits)
let dec_ps2 e =
  let bits = List.map
      (fun t -> if Emu.is_high (Emu.level_at e ~idle:Emu.L1 ~pin:ps2_dat ~t) then 1 else 0)
      (falling e ~pin:ps2_clk ~idle:Emu.L1) in
  match bits with
  | start :: rest when start = 0 ->
    let data_bits = take 8 rest in
    let v = fst (List.fold_left (fun (b, k) x -> (b lor (x lsl k), k + 1)) (0, 0) data_bits) in
    (match rest with
     | _ :: _ :: _ :: _ :: _ :: _ :: _ :: _ :: parity :: stop :: _ ->
       if stop = 1 && parity = odd_parity v then v else -1
     | _ -> -1)
  | _ -> -1

(* 6. CAN with bit-stuffing: after 5 identical bits a complementary stuff bit is
   inserted; levels sampled at bit centres, then the decoder destuffs *)
let can = 0 and canp = 20
let stuff bits =
  let out = ref [] and rv = ref (-1) and rl = ref 0 in
  List.iter (fun b ->
      out := b :: !out;
      if b = !rv then incr rl else (rv := b; rl := 1);
      if !rl = 5 then (let s = 1 - b in out := s :: !out; rv := s; rl := 1)) bits;
  List.rev !out
let can_prog bits = Array.of_list (List.map (fun b -> set ~pin:can ~delay:canp (if b = 1 then High else Low)) (stuff bits))
let dec_can e =
  let nphys = Array.length (pin_arr e ~pin:can) in
  let phys = List.init nphys (fun k ->
      if Emu.is_high (Emu.level_at e ~idle:Emu.L1 ~pin:can ~t:(k*canp + canp/2)) then 1 else 0) in
  let out = ref [] and rv = ref (-1) and rl = ref 0 and skip = ref false in
  List.iter (fun b ->
      if !skip then (skip := false; rv := b; rl := 1)
      else begin
        out := b :: !out;
        if b = !rv then incr rl else (rv := b; rl := 1);
        if !rl = 5 then skip := true
      end) phys;
  List.rev !out

(* 7. Wiegand: two lines D0/D1 idle high; a low pulse on D0 = bit 0, on D1 = bit 1;
   the decoder merges pulses from both lines by time *)
let wg_d0 = 0 and wg_d1 = 1 and wg_g = 5 and wg_gap = 20
let wiegand bits = Array.of_list (
  List.concat_map (fun b ->
      let p = if b = 1 then wg_d1 else wg_d0 in
      [ set ~pin:p ~delay:wg_g Low; set ~pin:p ~delay:wg_gap High ]) bits)
let dec_wiegand e nbits =
  let f0 = List.map (fun t -> (t, 0)) (falling e ~pin:wg_d0 ~idle:Emu.L1) in
  let f1 = List.map (fun t -> (t, 1)) (falling e ~pin:wg_d1 ~idle:Emu.L1) in
  take nbits (List.map snd (List.sort (fun (a, _) (b, _) -> compare a b) (f0 @ f1)))

(* 8. DMX512 receive framing: break (long low) + mark-after-break + UART byte (LSB) *)
let dmx = 0 and dp = 10
let dmx_byte v = Array.of_list (
  (set ~pin:dmx ~delay:(dp*10) Low
   :: set ~pin:dmx ~delay:dp High
   :: set ~pin:dmx ~delay:dp Low
   :: List.init 8 (fun k -> set ~pin:dmx ~delay:dp (if (v lsr k) land 1 = 1 then High else Low)))
  @ [ set ~pin:dmx ~delay:dp High ])
let dec_dmx events =
  match falling events ~pin:dmx ~idle:Emu.L1 with
  | _ :: t0 :: _ ->
    let b = ref 0 in
    for k = 0 to 7 do
      if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:dmx ~t:(t0 + dp*(k+1) + dp/2)) then b := !b lor (1 lsl k)
    done; !b
  | _ -> -1

(* 9. DCC: each bit = a pair of half-periods; short pair = 1, long pair = 0.
   The decoder measures the interval between successive edges (gap-based) *)
let dcc = 0 and dcc_short = 4 and dcc_long = 8
let dcc_frame bits =
  let widths = List.concat_map (fun b -> let w = if b = 1 then dcc_short else dcc_long in [ w; w ]) bits @ [ dcc_short ] in
  Array.of_list (List.mapi (fun i w -> set ~pin:dcc ~delay:w (if i land 1 = 0 then High else Low)) widths)
let dec_dcc e nbits =
  let t = Array.map (fun (x : Emu.event) -> x.Emu.t) (pin_arr e ~pin:dcc) in
  let gaps = Array.init (Array.length t - 1) (fun i -> t.(i+1) - t.(i)) in
  List.init nbits (fun k -> if gaps.(2*k) <= (dcc_short + dcc_long) / 2 then 1 else 0)

let () =
  Printf.printf "=== breadth blitz, batch 2: nine more protocols from the one ISA (C7) ===\n";
  check (Printf.sprintf "LIN     0xC3 -> 0x%02X" (dec_lin (run (lin_frame 0xC3))))
    (dec_lin (run (lin_frame 0xC3)) = 0xC3);
  check (Printf.sprintf "MIDI    0x90 -> 0x%02X" (dec_midi (run (midi_frame 0x90))))
    (dec_midi (run (midi_frame 0x90)) = 0x90);
  check (Printf.sprintf "SDI-12  0x4B (7E1) -> 0x%02X" (dec_sdi (run (sdi_frame 0x4B))))
    (dec_sdi (run (sdi_frame 0x4B)) = 0x4B);
  check (Printf.sprintf "I2S     0xBEEF -> 0x%04X" (dec_i2s (run (i2s_frame 0xBEEF))))
    (dec_i2s (run (i2s_frame 0xBEEF)) = 0xBEEF);
  check (Printf.sprintf "PS/2    0x6C -> 0x%02X" (dec_ps2 (run (ps2_frame 0x6C))))
    (dec_ps2 (run (ps2_frame 0x6C)) = 0x6C);
  let can_bits = [1;1;1;1;1;0;0;0;0;0;1;0;1] in
  check (Printf.sprintf "CAN+stuff [%s] round-trip" (String.concat "" (List.map string_of_int can_bits)))
    (dec_can (run (can_prog can_bits)) = can_bits);
  let wg_bits = [1;0;1;1;0;0;1;0;1] in
  check (Printf.sprintf "Wiegand [%s] round-trip" (String.concat "" (List.map string_of_int wg_bits)))
    (dec_wiegand (run (wiegand wg_bits)) (List.length wg_bits) = wg_bits);
  check (Printf.sprintf "DMX512  0x5A -> 0x%02X" (dec_dmx (run (dmx_byte 0x5A))))
    (dec_dmx (run (dmx_byte 0x5A)) = 0x5A);
  let dcc_bits = [1;0;1;1;0;0;1;0] in
  check (Printf.sprintf "DCC     [%s] round-trip" (String.concat "" (List.map string_of_int dcc_bits)))
    (dec_dcc (run (dcc_frame dcc_bits)) (List.length dcc_bits) = dcc_bits);
  if !fails = 0 then
    Printf.printf "breadth2: 9 protocols (LIN, MIDI, SDI-12, I2S, PS/2, CAN+bit-stuffing, Wiegand, DMX512, DCC) all generated from the one ISA + independently decoded.\n"
  else (Printf.eprintf "breadth2: %d FAILED\n" !fails; exit 1)
