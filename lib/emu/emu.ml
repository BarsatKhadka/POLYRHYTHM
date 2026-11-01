(* emu.ml -- a cycle-honest emulator for the PE-Chip appointment model.

   It executes an Isa program the way the hardware will: the sequencer runs the
   seven verbs, and every edge-producing instruction (SET/SHIFT) emits an
   appointment (fire_time, pin, value) and advances the time base by its delay.
   Control-flow instructions (LOAD/SETC/BRNZ) do NOT advance time -- that is the
   whole point of "timing is data": the program's instruction count does not
   change the waveform.  BRPIN/WAITPIN read a supplied input at the current time.

   Output is the list of edges = the pin waveform, which independent protocol
   decoders (decode.ml) then read back to bytes. This is methodology.md Layer 4/5
   in miniature: one definition (isa.ml) drives execution; an external decoder is
   the oracle. *)

type lvl = L0 | L1 | Lz

let lvl_of_value = function
  | 0 -> L0
  | 1 -> L1
  | 2 -> Lz
  | _ -> L0

let lvl_of_bit b = if b land 1 = 1 then L1 else L0

type event = { t : int; pin : int; v : lvl }

(* run returns the edge schedule plus observable control state, so a test can
   prove the engine *branched* and *re-timed* on unpredictable input, not just
   that a fixed schedule played out. *)
(* [appts] is the appointment stream the sequencer emits: (delta, pin, value)
   per SET/SHIFT, in execution order -- used to co-simulate against the RTL
   sequencer, which emits the same stream on its queue-write port. *)
type result =
  { events : event list
  ; appts : (int * int * int) list
  ; final_pc : int
  ; steps : int }

(* config-register indices (SET cfg) *)
let cfg_shiftdir = 0   (* 0 = LSB-first, 1 = MSB-first *)
let cfg_shiftwidth = 1 (* frame width in bits (default 8); MSB-first emits bit width-1 *)

type state = {
  mutable pc : int;
  mutable now : int;          (* the time base: time of the next edge *)
  mutable shifter : int;      (* 32-bit shift register *)
  mutable ca : int;
  mutable cb : int;
  mutable msb_first : bool;
  mutable width : int;        (* frame width for MSB-first shifts *)
  mutable events : event list; (* built in reverse *)
}

(* input stimulus: given pin and time, is the line high? default: high (idle). *)
let default_input (_pin : int) (_t : int) = true

let run ?(input = default_input) ?(max_steps = 100_000) (prog : Isa.t array) =
  let s = { pc = 0; now = 0; shifter = 0; ca = 0; cb = 0;
            msb_first = false; width = 8; events = [] } in
  let emit pin v = s.events <- { t = s.now; pin; v } :: s.events in
  let appts = ref [] in
  let steps = ref 0 in
  let running = ref true in
  while !running && !steps < max_steps do
    incr steps;
    if s.pc < 0 || s.pc >= Array.length prog then running := false
    else begin
      let i = prog.(s.pc) in
      let open Isa in
      (match i.op with
       | LOAD ->
         s.shifter <- i.operand; s.pc <- s.pc + 1
       | SET when is_cfg i ->
         if i.pin = cfg_shiftdir then s.msb_first <- (i.operand <> 0)
         else if i.pin = cfg_shiftwidth then s.width <- (if i.operand = 0 then 8 else i.operand);
         s.pc <- s.pc + 1
       | SET ->
         emit i.pin (lvl_of_value (value_bits i));
         appts := (i.operand, i.pin, value_bits i) :: !appts;
         s.now <- s.now + i.operand;
         s.pc <- s.pc + 1
       | SHIFT ->
         let bit = if s.msb_first then (s.shifter lsr (s.width - 1)) land 1 else s.shifter land 1 in
         emit i.pin (lvl_of_bit bit);
         appts := (i.operand, i.pin, bit) :: !appts;
         s.shifter <-
           if s.msb_first then (s.shifter lsl 1) land ((1 lsl s.width) - 1)
           else s.shifter lsr 1;
         s.now <- s.now + i.operand;
         s.pc <- s.pc + 1
       | SETC ->
         if ctr_sel i = 1 then s.cb <- i.operand else s.ca <- i.operand;
         s.pc <- s.pc + 1
       | BRNZ ->
         let sel = ctr_sel i in
         let c = if sel = 1 then s.cb else s.ca in
         if c = 0 then s.pc <- s.pc + 1
         else begin
           if sel = 1 then s.cb <- c - 1 else s.ca <- c - 1;
           s.pc <- i.operand
         end
       | BRPIN ->
         let hi = input i.pin s.now in
         let want = (level i = 1) in
         if hi = want then s.pc <- i.operand else s.pc <- s.pc + 1
       | WAITPIN ->
         let hi = input i.pin s.now in
         let want = (level i = 1) in
         if hi = want then s.pc <- s.pc + 1
         else s.now <- s.now + 1   (* stall: advance time, re-test *)
       | SETM ->
         (* A2 atomic multi-pin write: the mask (operand) selects pins; their target
            levels are the low 16 bits of the accumulator (staged by a prior LOAD);
            mode = flags[1:0] (Release => all masked pins go HiZ, else drive to the
            staged bit). Every masked pin gets an edge at the SAME [now] -- the
            hardware applies them in one clocked assignment, so there is no
            observable intermediate state. SETM is a zero-delay write: [now] is
            unchanged, exactly like a chained SET at the current time cursor. *)
         let mask = i.operand land 0xFFFF in
         let release = (i.flags land 0b11) = 2 in
         for p = 0 to 15 do
           if (mask lsr p) land 1 = 1 then
             emit p (if release then Lz else lvl_of_bit ((s.shifter lsr p) land 1))
         done;
         s.pc <- s.pc + 1
      )
    end
  done;
  { events = List.rev s.events; appts = List.rev !appts; final_pc = s.pc; steps = !steps }

(* ---- waveform rendering ---- *)

(* level of [pin] at time [t]; [idle] is the value before any edge. *)
let level_at events ~idle ~pin ~t =
  List.fold_left
    (fun acc e -> if e.pin = pin && e.t <= t then e.v else acc)
    idle events

let is_high = function L1 -> true | Lz -> true | L0 -> false

let last_time events = List.fold_left (fun a e -> max a e.t) 0 events

(* ---- a minimal VCD writer (a tangible waveform artifact) ---- *)
let write_vcd path ~pins ~names events =
  let oc = open_out path in
  let tmax = last_time events + 500 in
  Printf.fprintf oc "$timescale 1ns $end\n";
  List.iteri
    (fun idx _ ->
       Printf.fprintf oc "$var wire 1 %c %s $end\n"
         (Char.chr (33 + idx)) (List.nth names idx))
    pins;
  Printf.fprintf oc "$enddefinitions $end\n";
  let bit = function L0 -> '0' | L1 -> '1' | Lz -> 'z' in
  for t = 0 to tmax do
    let changed =
      List.exists (fun p ->
          List.exists (fun e -> e.pin = p && e.t = t) events) pins
    in
    if t = 0 || changed then begin
      Printf.fprintf oc "#%d\n" t;
      List.iteri
        (fun idx p ->
           let v = level_at events ~idle:L1 ~pin:p ~t in
           Printf.fprintf oc "%c%c\n" (bit v) (Char.chr (33 + idx)))
        pins
    end
  done;
  close_out oc
