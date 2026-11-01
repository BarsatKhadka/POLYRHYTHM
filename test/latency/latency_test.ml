(* latency_test.ml -- G5 reaction-latency benchmark on the REAL Hardcaml sequencer.

   We measure the input-edge-to-earliest-dependent-output-edge latency on
   [Seq.create ()] driven in Cyclesim, reusing the execsim harness wiring
   (run_rtl_react style): [pin_in] is a function of the running time base [now],
   and we read q_write / q_pin / q_value / now / pc after each clock.

   The number we publish is the REACTION LATENCY: from the clock cycle in which
   an input pin reaches the awaited level during a WAITPIN (the "match"), to the
   clock cycle in which the FIRST dependent output appointment is produced on the
   queue-write port (q_write) by the instruction right after the WAITPIN.

   Clock: 50 MHz => 20 ns / cycle.

   Breakdown of the end-to-end reaction (input edge -> appointment fires):
     sync    -- input edge to the WAITPIN sampling it on its decode/execute phase
     fetch   -- two-phase fetch of the post-WAITPIN instruction (2 clocks/instr)
     produce -- q_write asserted (concurrent with that execute phase)
     fire    -- the appointment then fires when the time base reaches its key
                (one more step)
   The "production latency" the regression asserts is (fetch incl. produce) =
   match -> q_write. *)

open Hardcaml

let ns_per_cycle = 20 (* 50 MHz *)

let fails = ref 0
let check name cond =
  Printf.printf "    [%s] %s\n" (if cond then "PASS" else "FAIL") name;
  if not cond then incr fails

(* ---- Cyclesim harness, wired exactly like execsim.ml ---- *)
let sim = Cyclesim.create (Seq.create ())
let instr  = Cyclesim.in_port sim "instr"
let qready = Cyclesim.in_port sim "q_ready"
let qempty = Cyclesim.in_port sim "q_empty"
let pin_in = Cyclesim.in_port sim "pin_in"
let clear  = Cyclesim.in_port sim "clear"
let pc_o = Cyclesim.out_port sim "pc"
let qw   = Cyclesim.out_port ~clock_edge:Side.Before sim "q_write"   (* appointment produced by THIS instr *)
let qp   = Cyclesim.out_port ~clock_edge:Side.Before sim "q_pin"
let qv   = Cyclesim.out_port ~clock_edge:Side.Before sim "q_value"
let nw_b = Cyclesim.out_port ~clock_edge:Side.Before sim "now"       (* key at q_write *)
let nw_a = Cyclesim.out_port sim "now"                               (* running now, post-edge *)

type sample = {
  cyc     : int;   (* 1-based clock-cycle index after reset *)
  pc_pre  : int;   (* pc fetched this cycle (drives instr) *)
  pc_post : int;   (* pc after the edge *)
  now_key : int;   (* now BEFORE the edge = the appointment key when q_write=1 *)
  qw      : int;
  qp      : int;
  qv      : int;
  pin_v   : int;   (* the 16-bit pin_in vector driven this cycle *)
}

(* Reactive trace: same structure as execsim's run_rtl_react -- pin_in = f(pin, now),
   with the pre-edge now equal to the previous post-edge now. Records a per-cycle
   trace so we can locate the WAITPIN match and the subsequent q_write. *)
let trace rom ~input ~max_cycles =
  qready := Bits.vdd; qempty := Bits.vdd; pin_in := Bits.of_int ~width:16 0;
  instr := Bits.of_int ~width:32 0;
  clear := Bits.vdd; Cyclesim.cycle sim; clear := Bits.gnd;
  let pc = ref 0 and now_mirror = ref 0 and cyc = ref 0 in
  let recs = ref [] in
  (try
     for _ = 1 to max_cycles do
       if !pc >= Array.length rom then raise Exit;
       incr cyc;
       let v =
         List.fold_left
           (fun a p -> if input p !now_mirror then a lor (1 lsl p) else a)
           0 (List.init 16 Fun.id)
       in
       pin_in := Bits.of_int ~width:16 v;
       let pc_pre = !pc in
       instr := Bits.of_int ~width:32 rom.(!pc);
       Cyclesim.cycle sim;
       let pc_post = Bits.to_int !pc_o in
       recs := { cyc = !cyc; pc_pre; pc_post;
                 now_key = Bits.to_int !nw_b;
                 qw = Bits.to_int !qw; qp = Bits.to_int !qp;
                 qv = (Bits.to_int !qv) land 1; pin_v = v } :: !recs;
       pc := pc_post;
       now_mirror := Bits.to_int !nw_a
     done
   with Exit -> ());
  List.rev !recs

(* The two-phase fetch means each instruction occupies 2 clocks (one to present
   pc to the program SRAM, one to decode/execute). The production latency is
   therefore expected to be exactly 2 cycles for every post-WAITPIN producer. *)
let expect_prod = 2

(* Measure one variant.
   wait_idx = pc of the WAITPIN/BRPIN that gates the reaction.
   wait_pin = the input pin that the reaction waits on. *)
let measure name (prog : Isa.t array) ~input ~wait_idx ~wait_pin =
  Printf.printf "  --- %s ---\n" name;
  let rom = Array.map Isa.encode prog in
  let tr = trace rom ~input ~max_cycles:4000 in
  (* first cycle a dependent appointment is produced on the queue-write port *)
  let qwrite = List.find_opt (fun r -> r.qw = 1) tr in
  match qwrite with
  | None ->
    check (name ^ ": a q_write was produced") false;
    Printf.printf "      (no q_write seen in %d cycles)\n" (List.length tr);
    (0, 0)
  | Some qr ->
    (* MATCH cycle: the last cycle, up to q_write, whose fetched pc is still the
       gating WAITPIN/BRPIN -- i.e. the cycle on which it finally advanced/branched
       to the dependent instruction. During the wait the fetched pc stays pinned
       at [wait_idx] (both fetch and stall phases); the match is where that ends. *)
    let match_cyc =
      List.fold_left
        (fun acc r -> if r.pc_pre = wait_idx && r.cyc <= qr.cyc then max acc r.cyc else acc)
        0 tr
    in
    (* INPUT EDGE cycle: first cycle the awaited pin is at level, up to the match. *)
    let edge_cyc =
      List.fold_left
        (fun acc r ->
           if acc = 0 && r.cyc <= match_cyc && (r.pin_v lsr wait_pin) land 1 = 1
           then r.cyc else acc)
        0 tr
    in
    let prod = qr.cyc - match_cyc in          (* match -> q_write (the published number) *)
    let sync = if edge_cyc = 0 then 0 else match_cyc - edge_cyc in
    Printf.printf
      "      input edge @cyc %d | WAITPIN/BRPIN match @cyc %d | q_write @cyc %d (pin=%d value=%d key=now:%d)\n"
      edge_cyc match_cyc qr.cyc qr.qp qr.qv qr.now_key;
    Printf.printf
      "      sync %d cyc (%d ns) + fetch/produce %d cyc (%d ns) => production latency %d cyc = %d ns\n"
      sync (sync * ns_per_cycle) prod (prod * ns_per_cycle) prod (prod * ns_per_cycle);
    check (Printf.sprintf "%s: production latency (match -> q_write) = %d cyc (%d ns)"
             name expect_prod (expect_prod * ns_per_cycle))
      (prod = expect_prod);
    (* sync alignment is deterministic in this harness: the edge always surfaces on
       a fetch phase, caught by the next decode/execute phase -> exactly 1 cycle. *)
    check (Printf.sprintf "%s: sync (input edge -> match) = 1 cyc (20 ns)" name)
      (sync = 1);
    (prod, sync)

let () =
  Printf.printf "=== G5 reaction-latency benchmark on the real Hardcaml sequencer ===\n";
  Printf.printf "    clock = 50 MHz => %d ns/cycle; two-phase fetch = 2 clocks/instruction\n\n" ns_per_cycle;

  let results = ref [] in
  let add r = results := r :: !results in

  (* Variant 1: WAITPIN pin8 level 1; then SET pin0.
     pin8 goes high once the time base reaches 5 (advanced by the WAITPIN stall). *)
  add (measure "WAITPIN -> SET"
         Isa.[| waitpin ~pin:8 ~level:1;
                set ~pin:0 ~delay:10 High |]
         ~input:(fun pin t -> if pin = 8 then t >= 5 else true)
         ~wait_idx:0 ~wait_pin:8);

  (* Variant 2: LOAD; WAITPIN pin8 level 1; then SHIFT pin0 (emits a data-bit edge). *)
  add (measure "WAITPIN -> SHIFT"
         Isa.[| load 0xB4;
                waitpin ~pin:8 ~level:1;
                shift ~pin:0 ~delay:10 () |]
         ~input:(fun pin t -> if pin = 8 then t >= 5 else true)
         ~wait_idx:1 ~wait_pin:8);

  (* Variant 3: BRPIN-driven branch then SET. BRPIN pin8 level 1 -> branch to the
     dependent SET (pc 2). Unlike WAITPIN, BRPIN does not stall-advance the time
     base; it reacts to the pin level sampled at its execute phase (pin8 asserted). *)
  add (measure "BRPIN branch -> SET"
         Isa.[| brpin ~pin:8 ~level:1 ~target:2;
                set ~pin:1 ~delay:10 Low;   (* fall-through decoy (pin low path) *)
                set ~pin:0 ~delay:10 High |] (* branch target: the dependent output *)
         ~input:(fun _ _ -> true (* every pin idle-high, so pin8 is at level 1 *))
         ~wait_idx:0 ~wait_pin:8);

  let prods = List.map fst !results in
  let min_prod = List.fold_left min max_int prods in
  let max_prod = List.fold_left max 0 prods in
  Printf.printf "\n  === summary ===\n";
  Printf.printf "    production latency (WAITPIN/BRPIN match -> first dependent q_write):\n";
  Printf.printf "      min = %d cyc (%d ns), typical = %d cyc (%d ns) across %d variants\n"
    min_prod (min_prod * ns_per_cycle) max_prod (max_prod * ns_per_cycle) (List.length prods);
  Printf.printf "    end-to-end reaction (input edge -> appointment fires):\n";
  Printf.printf "      sync 1 + fetch 1 + produce 1 + fire 1 = 4 cyc = %d ns\n" (4 * ns_per_cycle);
  Printf.printf "      (sync: edge->WAITPIN sample; fetch: phase-0 of post-wait instr;\n";
  Printf.printf "       produce: phase-1 asserts q_write; fire: time base reaches the key, +1 step)\n";

  if !fails = 0 then begin
    Printf.printf
      "\nlatency: reaction latency = %d cycles (%d ns) match->q_write, deterministic across all variants.\n"
      expect_prod (expect_prod * ns_per_cycle);
    exit 0
  end else begin
    Printf.eprintf "latency: %d measurement(s) off -- FAILED\n" !fails;
    exit 1
  end
