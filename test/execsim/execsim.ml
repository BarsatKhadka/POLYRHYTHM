(* execsim.ml -- emulator <-> RTL execution co-simulation (agreement 3, the full
   datapath, not just the decoder). The actual Hardcaml sequencer (lib/seq) is
   driven in Cyclesim from a program ROM; the appointment stream it emits on its
   queue-write port must equal, instruction for instruction, the stream the
   OCaml golden-model emulator produces for the same program. Instruction fetch
   is PC-feedback (loops/branches exercise the real control flow). *)

open Hardcaml

let fails = ref 0
let check name cond =
  Printf.printf "  [%s] %s\n" (if cond then "PASS" else "FAIL") name;
  if not cond then incr fails

let sim = Cyclesim.create (Seq.create ())
let instr  = Cyclesim.in_port sim "instr"
let qready = Cyclesim.in_port sim "q_ready"
let qempty = Cyclesim.in_port sim "q_empty"
let pin_in = Cyclesim.in_port sim "pin_in"
let clear  = Cyclesim.in_port sim "clear"
(* pc After the edge = the next instruction to fetch; the queue-write outputs
   Before the edge = the appointment emitted by THIS instruction (q_value reads
   the shifter pre-shift). *)
let pc_o = Cyclesim.out_port sim "pc"
let qw   = Cyclesim.out_port ~clock_edge:Side.Before sim "q_write"
let qd   = Cyclesim.out_port ~clock_edge:Side.Before sim "q_delta"
let qp   = Cyclesim.out_port ~clock_edge:Side.Before sim "q_pin"
let qv   = Cyclesim.out_port ~clock_edge:Side.Before sim "q_value"
let nw_b = Cyclesim.out_port ~clock_edge:Side.Before sim "now"  (* key at q_write *)
let nw_a = Cyclesim.out_port sim "now"                          (* running now, post-edge *)

let run_rtl rom =
  (* synchronous clear: pulse clear=1 for one clocked cycle to zero all regs *)
  qready := Bits.vdd; qempty := Bits.vdd; pin_in := Bits.of_int ~width:16 0;
  instr := Bits.of_int ~width:32 0;
  clear := Bits.vdd; Cyclesim.cycle sim; clear := Bits.gnd;
  let appts = ref [] in
  (* seed PC=0 (post-reset); take next-PC from the RTL *after* each cycle, since
     the out-port ref is only refreshed by [cycle], not by [reset]. *)
  let pc = ref 0 in
  (try
     for _ = 1 to 300 do
       if !pc >= Array.length rom then raise Exit;
       instr := Bits.of_int ~width:32 rom.(!pc);
       Cyclesim.cycle sim;
       if Bits.to_int !qw = 1 then
         appts := (Bits.to_int !qd, Bits.to_int !qp, Bits.to_int !qv) :: !appts;
       pc := Bits.to_int !pc_o
     done
   with Exit -> ());
  List.rev !appts

(* Reactive lockstep: a WAITPIN program driven with the SAME input model in the
   emulator and the RTL, comparing ABSOLUTE fire-times (the `now` key, not the
   delta). This is the direct regression test for the reactive-rebase fix: before
   it, the RTL froze `now` across the wait while the emulator advanced it, so the
   post-wait appointment's absolute key disagreed (and in the chip was stranded). *)
let run_rtl_react rom ~input =
  qready := Bits.vdd; qempty := Bits.vdd; pin_in := Bits.of_int ~width:16 0;
  instr := Bits.of_int ~width:32 0;
  clear := Bits.vdd; Cyclesim.cycle sim; clear := Bits.gnd;
  let appts = ref [] in
  let pc = ref 0 and now_mirror = ref 0 in
  (try
     for _ = 1 to 6000 do
       if !pc >= Array.length rom then raise Exit;
       (* drive pin_in = input(pin, now): pre-edge now == previous post-edge *)
       let v = List.fold_left (fun a p -> if input p !now_mirror then a lor (1 lsl p) else a) 0 (List.init 16 Fun.id) in
       pin_in := Bits.of_int ~width:16 v;
       instr := Bits.of_int ~width:32 rom.(!pc);
       Cyclesim.cycle sim;
       if Bits.to_int !qw = 1 then
         appts := (Bits.to_int !nw_b, Bits.to_int !qp, (Bits.to_int !qv) land 1) :: !appts;
       pc := Bits.to_int !pc_o;
       now_mirror := Bits.to_int !nw_a
     done
   with Exit -> ());
  List.rev !appts

let cosim_react name (prog : Isa.t array) ~input =
  let rom = Array.map Isa.encode prog in
  let rtl = run_rtl_react rom ~input in
  let gold = List.map (fun (e : Emu.event) -> (e.Emu.t, e.pin, if Emu.is_high e.v then 1 else 0))
      (Emu.run ~input prog).Emu.events in
  let show l = String.concat " " (List.map (fun (t, p, v) -> Printf.sprintf "(t=%d,p=%d,v=%d)" t p v) l) in
  if rtl <> gold then Printf.printf "    RTL:  %s\n    GOLD: %s\n" (show rtl) (show gold);
  check (Printf.sprintf "%s: RTL absolute fire-times = emulator (%d events, across a WAITPIN)" name (List.length gold))
    (rtl = gold)

(* Bidirectional at the RTL level: run a RECOGNIZER firmware (SPI-slave, built from
   WAITPIN/BRPIN/SET) through the real Hardcaml sequencer, driven by an SPI-master
   input, and check the recovered-bit output appointments match the emulator. This
   shows the recognition direction works on the generated datapath, not just the
   reference model. *)
let cosim_recognize name (prog : Isa.t array) ~input =
  let rom = Array.map Isa.encode prog in
  let rtl = List.map (fun (_, p, v) -> (p, v)) (run_rtl_react rom ~input) in
  let gold = List.map (fun (d, p, v) -> ignore d; (p, v land 1)) (Emu.run ~input prog).Emu.appts in
  let show l = String.concat " " (List.map (fun (p, v) -> Printf.sprintf "(p%d=%d)" p v) l) in
  if rtl <> gold then Printf.printf "    RTL:  %s\n    GOLD: %s\n" (show rtl) (show gold);
  check (Printf.sprintf "%s: RTL recognizer output = emulator (%d recovered bits)" name (List.length gold))
    (rtl = gold)

let cosim name (prog : Isa.t array) =
  let rom = Array.map Isa.encode prog in
  let rtl = run_rtl rom in
  let gold = (Emu.run prog).Emu.appts in
  let show l = String.concat " " (List.map (fun (d, p, v) -> Printf.sprintf "(%d,%d,%d)" d p v) l) in
  if rtl <> gold then (Printf.printf "    RTL:  %s\n    GOLD: %s\n" (show rtl) (show gold));
  check (Printf.sprintf "%s: RTL appts = emulator appts (%d appointments)" name (List.length gold))
    (rtl = gold)

let () =
  Printf.printf "=== emulator <-> RTL execution co-sim (appointment stream) ===\n";
  (* UART TX: LOAD, SETC, SET, a SHIFT loop (BRNZ), SET -- real control flow *)
  cosim "UART"
    Isa.[| load 0x55; setc ~counter:0 7;
           set ~pin:0 ~delay:434 Low;
           shift ~pin:0 ~delay:434 ();
           brnz ~counter:0 ~target:3;
           set ~pin:0 ~delay:434 High |];
  (* SPI MSB-first: SET_CFG shiftdir=1, then shift a byte out most-significant-bit
     first on an 8-bit frame. Exercises the shift-config the fuzzer found missing and
     we fixed -- confirms a NAMED MSB-first protocol matches the emulator on the RTL. *)
  cosim "spi-msb"
    Isa.[| set_cfg ~reg:Emu.cfg_shiftdir 1; set_cfg ~reg:Emu.cfg_shiftwidth 8;
           load 0xB4; setc ~counter:0 7;
           shift ~pin:1 ~delay:10 (); set ~pin:0 ~delay:10 High; set ~pin:0 ~delay:10 Low;
           brnz ~counter:0 ~target:4 |];
  (* mixed: multiple pins, all three SET values (0/1/Z), a short loop *)
  cosim "mixed"
    Isa.[| set ~pin:2 ~delay:5 High; set ~pin:3 ~delay:7 Low;
           load 0x0F; setc ~counter:0 2;
           shift ~pin:4 ~delay:3 ();
           brnz ~counter:0 ~target:4;
           set ~pin:2 ~delay:9 HiZ |];
  (* reactive: SET, then WAITPIN on pin 8 (goes high at t>=15), then SET.
     The post-wait appointment must land at the SAME absolute time in both. *)
  cosim_react "reactive"
    Isa.[| set ~pin:0 ~delay:10 High; waitpin ~pin:8 ~level:1; set ~pin:0 ~delay:10 Low |]
    ~input:(fun pin t -> if pin = 8 then t >= 15 else true);
  (* bidirectional: an SPI-slave RECOGNIZER (WAITPIN clock + BRPIN data + SET record)
     recovering byte 0xB4, through the real sequencer, output = emulator. *)
  let sck = 8 and mosi = 9 and period = 100 in
  let recognizer =
    Array.concat (List.init 8 (fun k ->
        let base = k * 4 in
        Isa.[| waitpin ~pin:sck ~level:1;
               brpin ~pin:mosi ~level:0 ~target:(base + 3);
               set ~pin:k ~delay:5 High;
               waitpin ~pin:sck ~level:0 |])) in
  let master byte pin t =
    if pin = sck then (t mod period) >= period / 2
    else if pin = mosi then (let k = t / period in k < 8 && ((byte lsr (7 - k)) land 1) = 1)
    else true in
  cosim_recognize "recognize" recognizer ~input:(master 0xB4);
  if !fails = 0 then
    Printf.printf "execsim: the Hardcaml sequencer executes the ISA identically to the golden model.\n"
  else (Printf.eprintf "execsim: %d FAILED\n" !fails; exit 1)
