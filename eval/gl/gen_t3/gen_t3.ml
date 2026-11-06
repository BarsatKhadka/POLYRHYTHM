(* gen.ml -- B2 whole-chip PULSE-WIDTH-CODED (DShot-class) loopback firmware generator.

   The sibling test/pulse_loopback/gen.ml lifts ONE pulse-timing family (servo PWM, a
   single pulse) onto the real RTL + gate netlist via the A3 TSTAMP edge-timestamp path.
   This generator lifts a MULTI-BIT pulse-WIDTH-coded family -- DShot -- onto the same
   real datapath. DShot sends a frame of bits back-to-back; each bit is a high pulse
   whose WIDTH encodes the bit (short = 0, long = 1) within a fixed bit period. So the
   recogniser is the servo recogniser repeated per bit: for each bit, arm a rising
   TSTAMP, drive the rising edge, WAITPIN high (so the single edge-capture unit catches
   it and disarms), arm a falling TSTAMP, hold high for the bit's width, drive the
   falling edge, WAITPIN low. The recovered bit = threshold(t_fall - t_rise).

   REDUCED WIDTH, stated honestly: real DShot is 16 bits (11 throttle + 1 telemetry + 4
   CRC). Each recognised bit costs 8 instructions (two armed-edge TSTAMPs gated by two
   WAITPINs -- the single-armed-edge-capture constraint, docs/input_appointments.md), so
   16 bits would need 16*8+2 = 130 words, over the 64-word flop program memory (AW=6).
   We therefore demonstrate a 7-bit DShot-class frame (7*8+2 = 58 words), exactly as the
   clocked loopback reduced SPI-16 -> SPI-12 and Manchester-8 -> Manchester-6 to fit the
   same 64-word memory. The CAPABILITY -- recognise a multi-bit pulse-WIDTH-coded frame
   from edge timestamps on the real chip -- is what this closes; the bit count is a
   memory-depth limit, not an architectural one (the SRAM program-memory variant lifts
   it). 2 timestamps/bit * 7 bits = 14 captures <= the 16-entry RX FIFO.

   Per bit b (W_b = W0 short if b=0, W1 long if b=1); pin0 = emitted line, pin1 = nop
   cursor-advance, pin8 = looped-back input:

     TSTAMP pin8 rising        ; arm rising, prev=low
     SET    p0=0 delay=LEAD     ; low lead; cursor advances (rising strictly after arm)
     SET    p0=1 delay=0        ; RISING -> captured t_rise[b]
     WAITPIN pin8==1            ; wait loop high (rising caught + synced, unit disarmed)
     TSTAMP pin8 falling        ; re-arm falling, prev=high
     SET    p1=1 delay=W_b      ; hold high for the bit width (nop pin advances cursor)
     SET    p0=0 delay=0        ; FALLING -> captured t_fall[b]
     WAITPIN pin8==0            ; wait loop low (falling caught + synced)
   ... repeated per bit, then SETC/BRNZ spin so the pc parks.

   Both edges of every bit traverse the SAME output->loop->2-flop-sync->edge-detector
   path, so the constant pipeline latency cancels in each width t_fall - t_rise (the RTL
   edge detector leaves a single constant +PIPE tick, which the threshold absorbs since
   it is identical for every bit). Bits are emitted LSB-first; the TB reconstructs the
   value from the 14 timestamps and asserts it equals the emitted payload. This generator
   MODEL-self-checks each firmware with the emulator (lib/emu) under the same loopback. *)

open Isa

let nbits = 3          (* 3-bit frame: 3*8+2 = 26 words <= 32-word thread slot *)
let lead  = 40         (* low lead before each rising edge (ticks) *)
let w0    = 20         (* high width for bit 0 (short) *)
let w1    = 40         (* high width for bit 1 (long)  *)
let thr   = (w0 + w1) / 2   (* decision threshold on recovered width (= 30) *)
let drv  = 5           (* uo_out[5]: thread3 owned emit line *)
let nop  = 6           (* uo_out[6]: thread3 owned cursor-advance pin *)
let loop_pin = 5       (* ui_in[5] = pin5, watched input (own(3)=0x00E0) *)

let build payload =
  let prog = ref [] in
  let add i = prog := i :: !prog in
  for i = 0 to nbits - 1 do
    let b = (payload lsr i) land 1 in
    let wb = if b = 1 then w1 else w0 in
    add (tstamp ~pin:loop_pin ~edge:Rising ());
    add (set ~delay:lead ~pin:drv Low);
    add (set ~delay:0 ~pin:drv High);         (* RISING -> t_rise[i] *)
    add (waitpin ~pin:loop_pin ~level:1);
    add (tstamp ~pin:loop_pin ~edge:Falling ());
    add (set ~delay:wb ~pin:nop High);        (* hold high for W_b *)
    add (set ~delay:0 ~pin:drv Low);          (* FALLING -> t_fall[i] *)
    add (waitpin ~pin:loop_pin ~level:0)
  done;
  let setc_idx = List.length !prog in
  add (setc ~counter:0 1);
  add (brnz ~counter:0 ~target:setc_idx);
  Array.of_list (List.rev !prog)

(* model-level loopback self-check. Unlike the single-pulse servo case, a multi-bit
   frame cannot recover its whole waveform from one idle-input pass: the default input
   is high, so every bit's trailing `WAITPIN pin8==0` stalls the program after the first
   bit. We instead bootstrap the loopback by FIXPOINT ITERATION -- each pass feeds back
   the pin0 waveform recovered so far, which unblocks one more bit's edges, until the
   event list stops growing. That converged waveform is exactly what the RTL testbench's
   physical uo_out[0]->uio_in[0] wire supplies in one real run. *)
let selfcheck prog =
  let run_loop evs =
    let input pin t =
      if pin = loop_pin then Emu.is_high (Emu.level_at evs ~idle:Emu.L0 ~pin:drv ~t)
      else true
    in
    Emu.run ~input ~max_steps:20000 prog
  in
  (* fixpoint: grow the fed-back waveform until the emitted event list stabilises *)
  let rec fix evs n =
    if n = 0 then evs
    else
      let evs' = (run_loop evs).Emu.events in
      if List.length evs' = List.length evs then evs' else fix evs' (n - 1)
  in
  let evs0 = (Emu.run ~max_steps:20000 prog).Emu.events in
  let evsN = fix evs0 (2 * nbits + 6) in
  let caps = (run_loop evsN).Emu.captures in
  let ts = List.filter_map (fun (tag, v) -> if tag = 2 then Some v else None) caps in
  let tsa = Array.of_list ts in
  if Array.length tsa < 2 * nbits then None
  else begin
    let rec_val = ref 0 in
    for i = 0 to nbits - 1 do
      let width = tsa.(2*i + 1) - tsa.(2*i) in
      if width >= thr then rec_val := !rec_val lor (1 lsl i)
    done;
    Some (Array.length tsa, !rec_val)
  end

let payloads = [ 0x00; 0x7F; 0x55; 0x2A; 0x49; 0x3C; 0x01; 0x40 ]

let () =
  let dir = if Array.length Sys.argv > 1 then Sys.argv.(1) else "." in
  let manifest = open_out (Filename.concat dir "manifest.txt") in
  Printf.printf
    "=== B2 PULSE-WIDTH-CODED loopback generator (DShot-%d; emit+recognise via TSTAMP in ONE whole-chip run) ===\n"
    nbits;
  Printf.printf "   bit widths: 0 -> %d ticks, 1 -> %d ticks; threshold %d; LEAD=%d (1 tick = 20 ns @ 50 MHz)\n\n"
    w0 w1 thr lead;
  let any_fail = ref false in
  List.iter
    (fun payload ->
       let prog = build payload in
       let nwords = Array.length prog in
       let name = Printf.sprintf "dshot7_%02x" payload in
       let model =
         match selfcheck prog with
         | Some (nts, rec_val) -> Printf.sprintf "%d ts -> 0x%02X" nts rec_val
         | None -> "MODEL-MISMATCH (too few timestamps)"
       in
       let ok = match selfcheck prog with Some (nts, rv) -> nts = 2*nbits && rv = payload | None -> false in
       if not ok then any_fail := true;
       let hexpath = Filename.concat dir (name ^ ".hex") in
       let oc = open_out hexpath in
       Array.iter (fun i -> Printf.fprintf oc "%08x\n" (Isa.encode i)) prog;
       close_out oc;
       Printf.printf "  %-12s payload=0x%02X words=%-2d  model-loopback: %-20s  [%s]\n"
         name payload nwords model (if ok then "OK" else "FAIL");
       (* manifest: name nwords nbits w0 w1 expected-payload *)
       Printf.fprintf manifest "%s %d %d %d %d %d\n" name nwords nbits w0 w1 payload)
    payloads;
  close_out manifest;
  if !any_fail then (Printf.eprintf "gen: model-level DShot loopback self-check FAILED\n"; exit 1)
  else
    Printf.printf "\ngen: all DShot-%d firmwares built + model-loopback self-checked (model recovers payload exactly); %s\n"
      nbits (Filename.concat dir "manifest.txt")
