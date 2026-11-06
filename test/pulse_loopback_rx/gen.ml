(* gen.ml -- B2 whole-chip PULSE-TIMING loopback firmware generator.

   The sibling generator test/loopback_rtl/gen.ml covers the CLOCKED / async-framed
   families (UART, clocked words) on the real RTL by SAMPLE-ing a looped-back line at
   bit centres. Those are recognised by *level at a scheduled instant*. The
   PULSE-TIMING families (servo PWM, IR-NEC, DShot) are instead recognised from
   *durations* = differences of EDGE TIMESTAMPS -- the A3 TSTAMP path
   (docs/input_appointments.md). This generator lifts ONE pulse-timing family,
   SERVO PWM, onto the real RTL + gate netlist via TSTAMP.

   Servo PWM: the servo angle is encoded in the width of a high pulse, nominally
   1.0 ms (min) .. 2.0 ms (max), repeated every 20 ms. We SCALE time by 1 ms -> 100
   ticks (1 tick = 1 clk = 20 ns at 50 MHz), so positions 1.00/1.25/1.50/1.75/2.00 ms
   become high-pulse widths of 100/125/150/175/200 ticks. (The 20 ms idle frame is
   not re-emitted in the RTL loop -- we emit and measure ONE pulse; the scaling and
   that boundary are stated honestly below and in README.md.) All timestamps stay
   well under 2^16 ticks, so the 16-bit RX-FIFO timestamp never wraps.

   ONE firmware per position both EMITS the pulse on output pin uo_out[0] and, in the
   SAME run, RECOGNISES it from the physically looped-back line uio_in[0] (pin 8) with
   two TSTAMP appointments -- rising then falling -- gated by WAITPIN so the single
   edge-capture unit catches the rising edge, disarms, and is re-armed for the falling
   edge. The recovered pulse width = t_fall - t_rise. The testbench
   rtl/pe_soc_pulse_loopback_tb.v wires uo_out[0] -> uio_in[0] and reads the two
   16-bit timestamps back over the A4 parallel port (black box), so the identical TB
   runs on RTL and on the flattened gate netlist.

   Emit+recognise program (single time cursor; pin1 is an unobserved "nop" used only
   to advance the cursor without touching the loop):

     TSTAMP pin8 rising        ; arm the edge watch (rising), prev=low
     SET    p0=0  delay=LEAD    ; low lead, cursor -> LEAD   (rising strictly after arm)
     SET    p0=1  delay=0       ; RISING edge at cursor=LEAD  -> captured: t_rise
     WAITPIN pin8==1            ; stall until the loop reads high (rising fired+synced,
                                 ;   PIFO drained) -> guarantees the rising was caught
                                 ;   and the capture unit is disarmed before re-arming
     TSTAMP pin8 falling        ; re-arm the edge watch (falling), prev=high
     SET    p1=1  delay=W       ; hold high, cursor -> LEAD+W (W = the servo position)
     SET    p0=0  delay=0       ; FALLING edge at cursor=LEAD+W -> captured: t_fall
     WAITPIN pin8==0            ; stall until the loop reads low (falling fired+synced)
     SETC/BRNZ spin             ; park the pc so it never re-arms off garbage memory

   Because both edges traverse the SAME output->loop->2-flop-sync->edge-detector path,
   the (constant) pipeline latency CANCELS in the difference t_fall - t_rise, so the
   recovered width equals W up to a single constant tick (the RTL edge-detector adds a
   fixed +1 between the two edges; see README). This generator MODEL-self-checks each
   firmware with the emulator (lib/emu) under the same loopback: the model recovers
   exactly W. The manifest records W; the TB asserts (recovered_width - 1) == W and
   that the cross-position deltas are EXACT (the +1 cancels across positions). *)

open Isa

let lead = 40          (* low lead before the rising edge (ticks) *)
let drv  = 0           (* uo_out[0]: the emitted pulse line *)
let nop  = 1           (* uo_out[1]: unobserved cursor-advance pin *)
let loop_pin = 0       (* _rx thread0 watches pin0 (own(0)=0x0001); loopback feeds ui_in[0] *)

(* a servo position: a human name, the real pulse time in microseconds, and the
   scaled high-pulse width W in ticks (1 ms -> 100 ticks). *)
type pos = { name : string; us : int; w : int }

let build p =
  let prog =
    [| tstamp ~pin:loop_pin ~edge:Rising ()         (* arm rising *)
     ; set ~delay:lead ~pin:drv Low                 (* low lead; cursor -> LEAD *)
     ; set ~delay:0 ~pin:drv High                   (* RISING at LEAD -> t_rise *)
     ; waitpin ~pin:loop_pin ~level:1               (* wait loop high (rising caught) *)
     ; tstamp ~pin:loop_pin ~edge:Falling ()        (* re-arm falling *)
     ; set ~delay:p.w ~pin:nop High                 (* hold high; cursor -> LEAD+W *)
     ; set ~delay:0 ~pin:drv Low                    (* FALLING at LEAD+W -> t_fall *)
     ; waitpin ~pin:loop_pin ~level:0               (* wait loop low (falling caught) *)
     ; setc ~counter:0 1
     ; brnz ~counter:0 ~target:8                    (* spin at addr 8 *)
    |]
  in
  prog

(* model-level loopback self-check: pass 1 with idle input recovers pin0's emitted
   waveform (the two WAITPINs cannot both pass under idle input, but every pin0 edge
   is emitted before the program stalls, so the event list is complete); pass 2 feeds
   that waveform back on pin8 and reads the two TSTAMP captures. Returns the recovered
   width. *)
let selfcheck prog =
  let evs0 = (Emu.run ~max_steps:5000 prog).Emu.events in
  let input pin t =
    if pin = loop_pin then Emu.is_high (Emu.level_at evs0 ~idle:Emu.L0 ~pin:drv ~t)
    else true
  in
  let caps = (Emu.run ~input ~max_steps:5000 prog).Emu.captures in
  let ts = List.filter_map (fun (tag, v) -> if tag = 2 then Some v else None) caps in
  match ts with
  | t_rise :: t_fall :: _ -> Some (List.length ts, t_fall - t_rise)
  | _ -> None

(* real servo range, scaled 1 ms -> 100 ticks *)
let positions =
  [ { name = "servo_1p00ms"; us = 1000; w = 100 }
  ; { name = "servo_1p25ms"; us = 1250; w = 125 }
  ; { name = "servo_1p50ms"; us = 1500; w = 150 }
  ; { name = "servo_1p75ms"; us = 1750; w = 175 }
  ; { name = "servo_2p00ms"; us = 2000; w = 200 } ]

let () =
  let dir = if Array.length Sys.argv > 1 then Sys.argv.(1) else "." in
  let manifest = open_out (Filename.concat dir "manifest.txt") in
  Printf.printf
    "=== B2 PULSE-TIMING loopback generator (servo PWM; emit+recognise via TSTAMP in ONE whole-chip run) ===\n";
  Printf.printf "   time scaling: 1 ms -> 100 ticks (1 tick = 1 clk = 20 ns @ 50 MHz); LEAD=%d ticks\n\n" lead;
  let any_fail = ref false in
  List.iter
    (fun p ->
       let prog = build p in
       let nwords = Array.length prog in
       let model =
         match selfcheck prog with
         | Some (nts, width) -> Printf.sprintf "%d timestamps -> width %d ticks" nts width
         | None -> "MODEL-MISMATCH (fewer than 2 timestamps)"
       in
       let ok =
         match selfcheck prog with Some (2, width) -> width = p.w | _ -> false
       in
       if not ok then any_fail := true;
       let hexpath = Filename.concat dir (p.name ^ ".hex") in
       let oc = open_out hexpath in
       Array.iter (fun i -> Printf.fprintf oc "%08x\n" (Isa.encode i)) prog;
       close_out oc;
       Printf.printf
         "  %-14s  %1d.%02d ms  W=%-3d ticks  words=%-2d  model-loopback: %-34s  [%s]\n"
         p.name (p.us / 1000) ((p.us mod 1000) / 10) p.w nwords model
         (if ok then "OK" else "FAIL");
       (* manifest: name nwords W(emitted-position-ticks) *)
       Printf.fprintf manifest "%s %d %d\n" p.name nwords p.w)
    positions;
  close_out manifest;
  if !any_fail then (Printf.eprintf "gen: model-level pulse loopback self-check FAILED\n"; exit 1)
  else
    Printf.printf
      "\ngen: all servo firmwares built + model-loopback self-checked (model recovers W exactly); %s\n"
      (Filename.concat dir "manifest.txt")
