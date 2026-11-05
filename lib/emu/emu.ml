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
  ; captures : (int * int) list  (* A3 RX stream: (tag, data). tag 1=SAMPLE (data =
                                    captured pin_in & mask), 2=TSTAMP (data = time of
                                    the watched edge). Built in execution order -- the
                                    golden model for the RTL RX FIFO (A4). *)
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
  mutable crc : int;          (* CRC16-USB coprocessor register (opcode CRC) *)
  mutable events : event list; (* built in reverse *)
}

(* input stimulus: given pin and time, is the line high? default: high (idle). *)
let default_input (_pin : int) (_t : int) = true

let run ?(input = default_input) ?(max_steps = 100_000) (prog : Isa.t array) =
  let s = { pc = 0; now = 0; shifter = 0; ca = 0; cb = 0;
            msb_first = false; width = 8; crc = 0xFFFF; events = [] } in
  let emit pin v = s.events <- { t = s.now; pin; v } :: s.events in
  let appts = ref [] in
  let captures = ref [] in
  let rx_fifo = ref [] in   (* RXLD queue: SAMPLE enqueues, RXLD dequeues into the accumulator *)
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
         (* SETM family: kind = flags[5:4]. OUTPUT is the A2 atomic masked write;
            SAMPLE/TSTAMP are the A3 input appointments. All are zero-delay ([now]
            unchanged), scheduled at the current time cursor. *)
         (match setm_kind i with
          | Output ->
            (* A2 atomic multi-pin write: mask (operand) selects pins; their target
               levels are the low 16 bits of the accumulator; mode=flags[1:0]
               (Release => HiZ). Every masked pin moves at the SAME [now]. *)
            let mask = i.operand land 0xFFFF in
            let release = (i.flags land 0b11) = 2 in
            for p = 0 to 15 do
              if (mask lsr p) land 1 = 1 then
                emit p (if release then Lz else lvl_of_bit ((s.shifter lsr p) land 1))
            done
          | Sample ->
            (* A3 timed sample: wait `delay` (staged in the accumulator -- a sample
               has no values to stage, so the accumulator carries the delay), then
               capture the (synchronized) input levels on the masked pins at the new
               fire time into the RX stream. `load delay; sample ~mask` schedules a
               sample `delay` ticks ahead; repeating walks forward (UART bit centres,
               1-Wire read slots). This is the one clean non-driving time advance. *)
            s.now <- s.now + (s.shifter land 0xFFFF);
            let mask = i.operand land 0xFFFF in
            let v = ref 0 in
            for p = 0 to 15 do
              if (mask lsr p) land 1 = 1 && input p s.now then v := !v lor (1 lsl p)
            done;
            captures := (1, !v) :: !captures;
            rx_fifo := !rx_fifo @ [ !v ]   (* enqueue for a later RXLD (bridge/parse) *)
          | RxLoad ->
            (* pop the RX FIFO head into the accumulator so firmware can re-emit it
               (bridge, B8) or compare-and-branch on it (A10). Empty -> 0. *)
            (match !rx_fifo with
             | x :: rest -> s.shifter <- x; rx_fifo := rest
             | [] -> s.shifter <- 0)
          | Tstamp ->
            (* A3 edge timestamp: find the next edge (flags[0]=rising) strictly
               after [now] on the one-hot watched pin, and record its time. Models
               the armed capture unit; [now] is not advanced (the sequencer does not
               block -- the capture happens in parallel). *)
            let rising = (i.flags land 1) = 1 in
            let pin = ref 0 in
            for p = 0 to 15 do if (i.operand lsr p) land 1 = 1 then pin := p done;
            let lvl t = input !pin t in
            let found = ref (-1) and t = ref (s.now + 1) in
            let limit = s.now + 1_000_000 in
            while !found < 0 && !t <= limit do
              let edge = if rising then (lvl !t && not (lvl (!t - 1)))
                         else (not (lvl !t) && lvl (!t - 1)) in
              if edge then found := !t else incr t
            done;
            captures := (2, !found) :: !captures);
         s.pc <- s.pc + 1
       | CRC ->
         (* on-chip CRC16-USB coprocessor; off the fire path, [now] unchanged *)
         (match crc_mode i with
          | m when m = crc_init -> s.crc <- 0xFFFF
          | m when m = crc_feed ->
            s.crc <- s.crc lxor (s.shifter land 0xFF);
            for _ = 0 to 7 do
              s.crc <- if s.crc land 1 = 1 then (s.crc lsr 1) lxor 0xA001 else s.crc lsr 1
            done
          | _ (* crc_read *) -> s.shifter <- (s.crc lxor 0xFFFF) land 0xFFFF);
         s.pc <- s.pc + 1
      )
    end
  done;
  { events = List.rev s.events; appts = List.rev !appts;
    captures = List.rev !captures; final_pc = s.pc; steps = !steps }

(* ---- A8 hardware-threads model (docs/hardware_threads.md) ----

   run_threads runs N program contexts, each confined to its own pin-ownership
   mask, and returns, per thread, the events that land on its owned pins, plus a
   single time-merged event stream. The model's point is the concurrency (C9 --
   several protocols at once) and the non-interference property (B4 -- a thread's
   owned-pin waveform is a function of its own program + inputs only).

   Modeling choice and honesty boundary: because the ownership masks are DISJOINT
   and the shared appointment queue is time-ordered, a thread's owned-pin events
   are independent of the others -- so the model computes each thread with the
   single-thread [run] and masks to its owned pins. This faithfully models the
   firing semantics (fire by time, disjoint pins never collide). What the MODEL
   does NOT capture is the shared-queue CONTENTION (round-robin issue + per-thread
   reserved quota): proving that contention cannot starve a thread out of its
   timing is the RTL + self-composition job (E7). So the model establishes C9 and
   the spatial half of B4; the RTL/proof establishes the temporal (no-starvation)
   half. The disjointness precondition is checked here. *)
type thread = { prog : Isa.t array; own : int }

let run_threads ?(input = default_input) ?(max_steps = 100_000) (threads : thread list) =
  (* precondition: ownership masks are pairwise disjoint (load-time check in HW) *)
  let seen = ref 0 in
  List.iter (fun t ->
      if t.own land !seen <> 0 then
        invalid_arg "Emu.run_threads: ownership masks overlap (must be disjoint)";
      seen := !seen lor t.own) threads;
  let per_thread =
    List.map (fun t ->
        let r = run ~input ~max_steps t.prog in
        let evs = List.filter (fun e -> (t.own lsr e.pin) land 1 = 1) r.events in
        (t.own, evs)) threads
  in
  let merged =
    List.concat_map snd per_thread
    |> List.stable_sort (fun a b -> compare a.t b.t)
  in
  (per_thread, merged)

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
