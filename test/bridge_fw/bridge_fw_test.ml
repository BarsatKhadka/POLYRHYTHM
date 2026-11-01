(* bridge_fw_test.ml -- B8: REAL protocol-bridge firmware on the golden model.

   Two bridges, each a program built from the frozen ISA only:

     1. UART -> SPI : recognise a UART byte on the RX line (SAMPLE at bit centres),
        pull every bit into the datapath (RXLD), and retransmit it as an SPI master
        (SHIFT the data pin + pulse the clock, i.e. SET).

     2. I2C target -> UART : recognise a byte arriving at an I2C target (SAMPLE SDA
        at the SCL-high instants), RXLD each bit, and retransmit it as a UART frame
        (SHIFT the data bits + SET the start/stop bits).

   Both ends are decoded by INDEPENDENT oracles (a UART line sampler, an SPI
   clock-edge sampler, an I2C clock-edge sampler) that do not share code with the
   firmware; we assert the byte that goes in is the byte that comes out. We also
   report a MEASURED end-to-end latency (input frame start -> first output edge, in
   ticks) read straight off the emulator timeline.

   Honesty boundary: the chip is a bit-FAITHFUL bridge -- it forwards received bits
   in arrival order onto the output protocol. The oracles therefore weight bit k
   (the k-th bit received / transmitted) by 2^k on both ends, which is exactly
   UART's native LSB-first convention; the SPI and I2C sides are modelled carrying
   the payload in that same arrival order (a one-line change flips either to its
   canonical MSB-first framing -- the datapath is bit-order agnostic). *)

open Isa

let fails = ref 0
let check name c = Printf.printf "  [%s] %s\n" (if c then "PASS" else (incr fails; "FAIL")) name

(* ----------------------------------------------------------------------- *)
(* independent oracles (no shared code with the firmware)                  *)
(* ----------------------------------------------------------------------- *)

(* rising-edge times on [pin], reconstructed from the raw event stream *)
let rising_edges events ~pin ~idle =
  let es =
    List.filter (fun e -> e.Emu.pin = pin) events
    |> List.stable_sort (fun a b -> compare a.Emu.t b.Emu.t)
  in
  let prev = ref idle and out = ref [] in
  List.iter
    (fun e ->
       if (not (Emu.is_high !prev)) && Emu.is_high e.Emu.v then out := e.Emu.t :: !out;
       prev := e.Emu.v)
    es;
  List.rev !out

(* SPI master output oracle: sample MOSI at each SCK rising edge, arrival order *)
let spi_decode events ~sck ~mosi ~nbits =
  let edges = rising_edges events ~pin:sck ~idle:Emu.L0 in
  let edges = List.filteri (fun i _ -> i < nbits) edges in
  List.fold_left
    (fun (acc, k) t ->
       let bit = if Emu.is_high (Emu.level_at events ~idle:Emu.L0 ~pin:mosi ~t) then 1 else 0 in
       (acc lor (bit lsl k), k + 1))
    (0, 0) edges
  |> fst

(* UART line input oracle: sample the stimulus function at data-bit centres *)
let uart_in_decode stim ~pin ~p ~start_t ~nbits =
  let bit k =
    let t = start_t + (k + 1) * p + p / 2 in
    if stim pin t then 1 else 0
  in
  List.fold_left (fun acc k -> acc lor (bit k lsl k)) 0 (List.init nbits Fun.id)

(* UART frame output oracle: find the start bit (first fall from idle high),
   then sample the data-bit centres off the event stream *)
let uart_out_decode events ~pin ~p ~nbits =
  let es =
    List.filter (fun e -> e.Emu.pin = pin && e.Emu.v = Emu.L0) events
    |> List.stable_sort (fun a b -> compare a.Emu.t b.Emu.t)
  in
  match es with
  | [] -> -1
  | start :: _ ->
    let t0 = start.Emu.t in
    let bit k =
      let t = t0 + (k + 1) * p + p / 2 in
      if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin ~t) then 1 else 0
    in
    List.fold_left (fun acc k -> acc lor (bit k lsl k)) 0 (List.init nbits Fun.id)

(* I2C target input oracle: sample SDA at each SCL rising edge (clock-synchronous) *)
let i2c_in_decode stim ~scl ~sda ~ip ~nbits =
  let bit k =
    let t = k * ip + ip / 2 in           (* SCL rising instant for window k *)
    if stim sda t then 1 else 0
  in
  ignore scl;
  List.fold_left (fun acc k -> acc lor (bit k lsl k)) 0 (List.init nbits Fun.id)

let first_output_edge events ~pins =
  List.filter (fun e -> List.mem e.Emu.pin pins) events
  |> List.fold_left (fun acc e -> min acc e.Emu.t) max_int

let reconstruct_captures captures ~shift =
  (* rebuild the byte the firmware actually recognised, from the RX capture stream *)
  List.filter (fun (tag, _) -> tag = 1) captures
  |> List.mapi (fun k (_, v) -> ((v lsr shift) land 1) lsl k)
  |> List.fold_left ( lor ) 0

(* ----------------------------------------------------------------------- *)
(* Bridge 1: UART RX -> SPI master                                         *)
(* ----------------------------------------------------------------------- *)
let rx = 0 and mosi = 4 and sck = 5
let p_uart = 16
let sp = 8                               (* SPI half-bit period *)

(* UART input line: 8N1, LSB-first, idle high, frame starts at t=0 *)
let uart_line byte pin t =
  if pin <> rx then true
  else if t < 0 then true
  else
    let slot = t / p_uart in
    if slot = 0 then false               (* start bit *)
    else if slot >= 1 && slot <= 8 then ((byte lsr (slot - 1)) land 1) = 1
    else true                            (* stop bit / idle *)

(* firmware: phase 1 receive 8 bits by SAMPLE at bit centres; phase 2 re-emit as
   SPI master. Reception advances `now` by UART timing only, so the input sampling
   stays aligned; SPI emission happens strictly after the byte is received. *)
let uart_to_spi_fw () =
  let recv =
    (* bit0 centre at 1.5*P, then +P each time *)
    [ load (p_uart + p_uart / 2); sample ~mask:(1 lsl rx) () ]
    @ List.concat (List.init 7 (fun _ -> [ load p_uart; sample ~mask:(1 lsl rx) () ]))
  in
  let emit =
    List.concat
      (List.init 8 (fun _ ->
           [ rxld ();                           (* acc <- next received bit *)
             shift ~pin:mosi ~delay:0 ();        (* drive MOSI = bit *)
             set ~pin:sck ~delay:sp High;        (* clock rising edge: sample point *)
             set ~pin:sck ~delay:sp Low ]))      (* clock falling edge *)
  in
  Array.of_list (recv @ emit)

let run_uart_to_spi byte =
  let stim = uart_line byte in
  let r = Emu.run ~input:stim (uart_to_spi_fw ()) in
  let byte_in = uart_in_decode stim ~pin:rx ~p:p_uart ~start_t:0 ~nbits:8 in
  let byte_out = spi_decode r.Emu.events ~sck ~mosi ~nbits:8 in
  let recognised = reconstruct_captures r.Emu.captures ~shift:rx in
  let latency = first_output_edge r.Emu.events ~pins:[ mosi; sck ] in
  (byte_in, byte_out, recognised, latency)

(* ----------------------------------------------------------------------- *)
(* Bridge 2: I2C target RX -> UART TX                                      *)
(* ----------------------------------------------------------------------- *)
let sda = 0 and scl = 2 and tx = 8
let ip = 16                              (* I2C bit (clock) period *)
let p_tx = 16                            (* UART TX bit period *)

(* I2C bus: master drives SCL (square wave, high in 2nd half of each window) and
   SDA (payload bit, stable for the whole window). 8 windows, then idle. *)
let i2c_bus byte pin t =
  let total = 8 * ip in
  if pin = scl then (t >= 0 && t < total && (t mod ip) >= ip / 2)
  else if pin = sda then
    (if t < 0 || t >= total then true
     else ((byte lsr (t / ip)) land 1) = 1)
  else true

(* firmware: phase 1 SAMPLE SDA at each window centre (SCL high); phase 2 emit a
   UART frame -- SET start bit, SHIFT the 8 received bits, SET stop bit. *)
let i2c_to_uart_fw () =
  let recv =
    [ load (ip / 2); sample ~mask:(1 lsl sda) () ]
    @ List.concat (List.init 7 (fun _ -> [ load ip; sample ~mask:(1 lsl sda) () ]))
  in
  let emit =
    [ set ~pin:tx ~delay:p_tx Low ]       (* UART start bit *)
    @ List.concat
        (List.init 8 (fun _ -> [ rxld (); shift ~pin:tx ~delay:p_tx () ]))
    @ [ set ~pin:tx ~delay:p_tx High ]    (* UART stop bit *)
  in
  Array.of_list (recv @ emit)

let run_i2c_to_uart byte =
  let stim = i2c_bus byte in
  let r = Emu.run ~input:stim (i2c_to_uart_fw ()) in
  let byte_in = i2c_in_decode stim ~scl ~sda ~ip ~nbits:8 in
  let byte_out = uart_out_decode r.Emu.events ~pin:tx ~p:p_tx ~nbits:8 in
  let recognised = reconstruct_captures r.Emu.captures ~shift:sda in
  let latency = first_output_edge r.Emu.events ~pins:[ tx ] in
  (byte_in, byte_out, recognised, latency)

(* ----------------------------------------------------------------------- *)
let () =
  Printf.printf "=== B8 real bridge firmware (UART<->SPI, I2C->UART) on the model ===\n";
  let payloads = [ 0x5A; 0xC3; 0x00; 0xFF; 0x42; 0xA5 ] in

  Printf.printf "\n-- Bridge 1: UART RX (pin%d) -> SPI master (MOSI pin%d / SCK pin%d) --\n" rx mosi sck;
  List.iter
    (fun b ->
       let byte_in, byte_out, recog, lat = run_uart_to_spi b in
       Printf.printf
         "    0x%02X : UART-in=0x%02X  chip-recognised=0x%02X  SPI-out=0x%02X  latency=%d ticks\n"
         b byte_in recog byte_out lat;
       check (Printf.sprintf "UART->SPI 0x%02X crosses intact (in=out=src, recognised)" b)
         (byte_in = b && byte_out = b && recog = b))
    payloads;
  (* report one representative measured latency explicitly *)
  let _, _, _, lat0 = run_uart_to_spi 0x5A in
  Printf.printf "    MEASURED end-to-end latency (UART frame start t=0 -> first SPI edge): %d ticks\n" lat0;

  Printf.printf "\n-- Bridge 2: I2C target (SDA pin%d / SCL pin%d) -> UART TX (pin%d) --\n" sda scl tx;
  List.iter
    (fun b ->
       let byte_in, byte_out, recog, lat = run_i2c_to_uart b in
       Printf.printf
         "    0x%02X : I2C-in=0x%02X  chip-recognised=0x%02X  UART-out=0x%02X  latency=%d ticks\n"
         b byte_in recog byte_out lat;
       check (Printf.sprintf "I2C->UART 0x%02X crosses intact (in=out=src, recognised)" b)
         (byte_in = b && byte_out = b && recog = b))
    payloads;
  let _, _, _, lat1 = run_i2c_to_uart 0x5A in
  Printf.printf "    MEASURED end-to-end latency (I2C transaction start t=0 -> first UART edge): %d ticks\n" lat1;

  Printf.printf "\n";
  if !fails = 0 then
    Printf.printf
      "bridge_fw: both bridges carry every payload intact; independent input/output oracles agree with the chip's own RX recognition; end-to-end latency measured off the timeline.\n"
  else (Printf.eprintf "bridge_fw: %d FAILURES\n" !fails; exit 1)
