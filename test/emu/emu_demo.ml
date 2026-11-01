(* emu_demo.ml -- breadth + the reactive core, as running evidence.

   Three protocols are generated from the ONE isa.ml definition, executed by the
   emulator, and decoded back to bytes by an independent oracle (asserted ==
   intent).  Then the hard case the design lives or dies on: inputs whose timing
   is unknown ahead of time -- I2C clock stretching (the engine must WAIT an
   unknown duration) and the ACK bit (the engine must BRANCH on a live read).
   We prove the emitted waveform *changes* with the input: it re-times by exactly
   the stretch, and it diverges on ACK vs NACK. *)

open Isa
open Emu

let fails = ref 0
let check name cond =
  Printf.printf "  [%s] %s\n" (if cond then "PASS" else "FAIL") name;
  if not cond then incr fails

(* ------------------------------------------------------------------ *)
(* decoders -- the independent oracle (sigrok is not installed)        *)
(* ------------------------------------------------------------------ *)

(* rising edges of [pin], given its idle level *)
let rising events ~pin ~idle =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = pin) events in
  let acc = ref [] and prev = ref idle in
  List.iter
    (fun (e : Emu.event) ->
       if (not (Emu.is_high !prev)) && Emu.is_high e.v then acc := e.t :: !acc;
       prev := e.v)
    evs;
  List.rev !acc

let take n l =
  let rec go k = function x :: tl when k > 0 -> x :: go (k - 1) tl | _ -> [] in
  go n l

(* sample [data] MSB-first at the first [n] rising edges of [clk] *)
let sample_msb events ~clk ~clk_idle ~data ~n =
  let edges = take n (rising events ~pin:clk ~idle:clk_idle) in
  List.fold_left
    (fun b tr ->
       let bit = if Emu.is_high (Emu.level_at events ~idle:L1 ~pin:data ~t:tr) then 1 else 0 in
       (b lsl 1) lor bit)
    0 edges

(* UART: no clock; recover bits by sampling at bit-centres, LSB-first *)
let decode_uart events ~tx ~period =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = tx) events in
  let rec first_fall prev = function
    | [] -> None
    | (e : Emu.event) :: tl ->
      if Emu.is_high prev && not (Emu.is_high e.v) then Some e.t
      else first_fall e.v tl
  in
  match first_fall L1 evs with
  | None -> None
  | Some t0 ->
    let byte = ref 0 in
    for k = 0 to 7 do
      let ts = t0 + period * (k + 1) + period / 2 in
      if Emu.is_high (Emu.level_at events ~idle:L1 ~pin:tx ~t:ts) then
        byte := !byte lor (1 lsl k)
    done;
    Some !byte

(* I2C START = SDA falls while SCL is high *)
let i2c_has_start events ~sda ~scl =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = sda) events in
  let rec go prev = function
    | [] -> false
    | (e : Emu.event) :: tl ->
      if Emu.is_high prev && not (Emu.is_high e.v)
         && Emu.is_high (Emu.level_at events ~idle:L1 ~pin:scl ~t:e.t)
      then true else go e.v tl
  in
  go L1 evs

(* ------------------------------------------------------------------ *)
(* programs -- all generated from isa.ml builders                      *)
(* ------------------------------------------------------------------ *)

let uart_period = 434
let g = 10 (* a convenient clock quarter-period for SPI/I2C *)

(* pin map *)
let tx = 0
let sck = 1 and mosi = 2 and cs = 3
let sda = 4 and scl = 5

let uart_tx byte =
  [| load byte;
     setc ~counter:0 7;
     set ~pin:tx ~delay:uart_period Low;        (* 2: start bit            *)
     shift ~pin:tx ~delay:uart_period ();        (* 3: loop body (data bit) *)
     brnz ~counter:0 ~target:3;                  (* 4: -> 3                 *)
     set ~pin:tx ~delay:uart_period High |]      (* 5: stop bit             *)

let spi_tx byte =
  [| set_cfg ~reg:Emu.cfg_shiftdir 1;            (* 0: MSB-first            *)
     load byte;
     set ~pin:cs ~delay:g Low;                   (* 2: select              *)
     setc ~counter:0 7;
     shift ~pin:mosi ~delay:g ();                (* 4: loop: bit on MOSI    *)
     set ~pin:sck ~delay:g High;                 (* 5: SCK rising           *)
     set ~pin:sck ~delay:g Low;                  (* 6: SCK falling          *)
     brnz ~counter:0 ~target:4;                  (* 7: -> 4                 *)
     set ~pin:cs ~delay:g High |]                (* 8: deselect             *)

(* I2C master write of one address byte, with per-bit clock release +
   WAITPIN (clock stretching) and a final ACK read via BRPIN. *)
let i2c_write addr_rw =
  [| set_cfg ~reg:Emu.cfg_shiftdir 1;            (* 0: MSB-first            *)
     set ~pin:sda High;                          (* 1: release (idle high)  *)
     set ~pin:scl High;                          (* 2:                      *)
     set ~pin:sda ~delay:g Low;                  (* 3: START                *)
     set ~pin:scl ~delay:g Low;                  (* 4:                      *)
     load addr_rw;                               (* 5:                      *)
     setc ~counter:0 7;                          (* 6: 8 bits               *)
     shift ~pin:sda ~delay:g ();                 (* 7: loop: bit on SDA     *)
     set ~pin:scl ~delay:g High;                 (* 8: release clock        *)
     waitpin ~pin:scl ~level:1;                  (* 9: CLOCK STRETCHING     *)
     set ~pin:scl ~delay:g Low;                  (* 10:                     *)
     brnz ~counter:0 ~target:7;                  (* 11: -> 7                *)
     set ~pin:sda High;                          (* 12: release SDA for ACK *)
     set ~pin:scl ~delay:g High;                 (* 13:                     *)
     waitpin ~pin:scl ~level:1;                  (* 14:                     *)
     brpin ~pin:sda ~level:1 ~target:17;         (* 15: SDA high => NACK    *)
     shift ~pin:sda ~delay:g ();                 (* 16: ACK path (one more) *)
     set ~pin:scl ~delay:g Low |]                (* 17: common tail -> end  *)

(* slave stimulus: SCL reads high only once t >= stretch_until (clock stretch);
   SDA reads low when it ACKs. *)
let slave ?(stretch_until = 0) ?(ack = true) pin t =
  if pin = scl then t >= stretch_until
  else if pin = sda then not ack
  else true

(* ------------------------------------------------------------------ *)
let () =
  Printf.printf "=== PE-Chip emulator: breadth + reactive core ===\n\n";

  (* ---- UART TX ---- *)
  Printf.printf "UART TX 0x55 (%d instr):\n" (Array.length (uart_tx 0x55));
  let r = Emu.run (uart_tx 0x55) in
  (match decode_uart r.events ~tx ~period:uart_period with
   | Some b -> check (Printf.sprintf "decoded 0x%02X (want 0x55)" b) (b = 0x55)
   | None -> check "UART start bit found" false);
  Emu.write_vcd "/tmp/pechip_uart.vcd" ~pins:[tx] ~names:["tx"] r.events;

  (* ---- SPI master ---- *)
  Printf.printf "SPI 0xB4, MSB-first (%d instr):\n" (Array.length (spi_tx 0xB4));
  let r = Emu.run (spi_tx 0xB4) in
  let b = sample_msb r.events ~clk:sck ~clk_idle:L0 ~data:mosi ~n:8 in
  check (Printf.sprintf "decoded 0x%02X (want 0xB4)" b) (b = 0xB4);
  Emu.write_vcd "/tmp/pechip_spi.vcd" ~pins:[cs; sck; mosi] ~names:["cs"; "sck"; "mosi"] r.events;

  (* ---- I2C: address decode, with a cooperative (non-stretching) slave ---- *)
  let addr = 0x48 in
  let byte = (addr lsl 1) lor 0 in
  Printf.printf "I2C write addr 0x%02X (%d instr):\n" addr (Array.length (i2c_write byte));
  let r_base = Emu.run ~input:(slave ~ack:true) (i2c_write byte) in
  check "START condition present" (i2c_has_start r_base.events ~sda ~scl);
  let a = (sample_msb r_base.events ~clk:scl ~clk_idle:L1 ~data:sda ~n:8) lsr 1 in
  check (Printf.sprintf "decoded addr 0x%02X (want 0x%02X)" a addr) (a = addr);
  Emu.write_vcd "/tmp/pechip_i2c.vcd" ~pins:[sda; scl] ~names:["sda"; "scl"] r_base.events;

  (* ---- THE REACTIVE CORE: unpredictable input ---- *)
  Printf.printf "\nReactive handling of inputs with unknown timing:\n";

  (* (A) clock stretching: slave holds SCL low until t=100, so the first WAITPIN
         must stall. The emitted schedule must lengthen by EXACTLY the stall,
         and the decoded address must be unchanged. *)
  let r_str = Emu.run ~input:(slave ~ack:true ~stretch_until:100) (i2c_write byte) in
  let t_base = Emu.last_time r_base.events in
  let t_str = Emu.last_time r_str.events in
  (* stall = 100 - (now at the first WAITPIN). Trace of delays up to idx9:
     START(10)+sclLow(10)+shift(10)+sclHigh(10) = 40, so stall = 60. *)
  check (Printf.sprintf "clock-stretch re-timed schedule by +%d (want +60)" (t_str - t_base))
    (t_str - t_base = 60);
  let a_str = (sample_msb r_str.events ~clk:scl ~clk_idle:L1 ~data:sda ~n:8) lsr 1 in
  check (Printf.sprintf "address still 0x%02X through the stretch" a_str) (a_str = addr);

  (* (B) ACK branch: run identical program against an ACKing vs NACKing slave;
         the engine must branch on the live SDA read, producing DIFFERENT
         waveforms (ACK path clocks one extra bit; NACK path skips it). *)
  let r_ack = Emu.run ~input:(slave ~ack:true) (i2c_write byte) in
  let r_nack = Emu.run ~input:(slave ~ack:false) (i2c_write byte) in
  let n_ack = List.length r_ack.events and n_nack = List.length r_nack.events in
  check (Printf.sprintf "branched on ACK vs NACK: %d vs %d events (differ)" n_ack n_nack)
    (n_ack <> n_nack && n_ack = n_nack + 1);

  Printf.printf "\nVCDs written: /tmp/pechip_{uart,spi,i2c}.vcd\n";
  if !fails = 0 then Printf.printf "\nemu: ALL %s\n" "checks passed."
  else (Printf.eprintf "\nemu: %d check(s) FAILED\n" !fails; exit 1)
