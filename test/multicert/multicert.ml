(* multicert.ml -- COMBINED multi-thread (four-thread) TIMING ADMISSION certificate.

   test/schedcert certifies ONE firmware's A2 runway (every appointment is PRODUCED
   before its deadline, using the two-phase-fetch timing model). That is necessary
   but, on the shared-queue four-thread engine, NOT sufficient: the PIFO has a SINGLE
   fire port, so a thread's due appointment can be DELAYED by other threads' due
   appointments contending for that port.

   formal/temporal_isolation_z3.py proves that delay is BOUNDED and
   PROGRAM-INDEPENDENT: a thread's appointment fires within
      QF = (N-1)*QUOTA + POOL  cycles
   of its due time, where N=4, QUOTA=3, POOL=16-N*QUOTA=4  =>  QF = 13 cycles
   (the reserved-quota budget; proven inductive + bounded, with a load-bearing
   negative control). That bound is what makes a four-thread *admission* check
   possible.

   The useful question, though, is NOT "is the jitter <= 13 cycles" -- it always is.
   It is "is 13 cycles ACCEPTABLE for THIS protocol?" 13 cycles is a concrete time:
      50 MHz (20 ns):  13 * 20 ns = 260 ns
      40 MHz (25 ns):  13 * 25 ns = 325 ns   (the four-thread engine's closed clock)
   260-325 ns is negligible against a slow UART bit-sampling margin but can violate a
   tight pulse-width tolerance. This tool decides ACCEPTED / REJECTED for a concrete
   four-thread configuration by checking, per thread:
      (A2)   its own firmware is schedulable (worst-case runway slack >= 0), AND
      (ISO)  the worst-case cross-thread fire jitter QF*period <= the thread's
             DECLARED timing tolerance.
   The config is ACCEPTED iff every thread passes both; otherwise REJECTED, naming
   the offending thread/protocol and the failing margin. Honest scope: the ISO bound
   is exactly the proven QF (no tighter), under its assumptions (each thread stays
   within its reserved quota and A2 holds); we never invent a tighter bound. *)

open Isa

(* ===== A2 per-firmware runway -- same timing model as test/schedcert ===== *)
let cpi = 2   (* clocks per instruction: two-phase fetch *)

let trace prog =
  let pc = ref 0 and now = ref 0 and steps = ref 0 and ca = ref 0 and cb = ref 0 in
  let emits = ref [] and reactive = ref false and guard = ref 0 in
  (try
     while !guard < 1_000_000 do
       incr guard;
       if !pc < 0 || !pc >= Array.length prog then raise Exit;
       let i = prog.(!pc) in
       incr steps;
       (match i.op with
        | LOAD -> incr pc
        | CRC -> incr pc
        | SET when is_cfg i -> incr pc
        | SET | SHIFT ->
          emits := (!steps, !now) :: !emits;
          now := !now + i.operand; incr pc
        | SETC -> (if ctr_sel i = 1 then cb else ca) := i.operand; incr pc
        | BRNZ ->
          let sel = ctr_sel i in
          let c = if sel = 1 then !cb else !ca in
          if c = 0 then incr pc
          else ((if sel = 1 then cb := c - 1 else ca := c - 1); pc := i.operand)
        | BRPIN -> incr pc
        | SETM -> emits := (!steps, !now) :: !emits; incr pc
        | WAITPIN -> reactive := true; raise Exit)
     done
   with Exit -> ());
  (List.rev !emits, !reactive)

(* returns (a2_ok, worst_slack_clocks_or_none, reactive) *)
let certify_a2 prog =
  let emits, reactive = trace prog in
  match emits with
  | [] | [_] -> (true, None, reactive)
  | (s0, f0) :: rest ->
    let worst = ref max_int in
    List.iter (fun (s, f) ->
        let e = cpi * (s - s0) in
        let deadline = f - f0 in
        let slack = deadline - e in
        if slack < !worst then worst := slack) rest;
    (!worst >= 0, Some !worst, reactive)

(* ===== the proven cross-thread jitter bound (formal/temporal_isolation_z3.py) ==== *)
let n_threads = 4
let quota     = 3
let depth     = 16
let pool      = depth - n_threads * quota        (* = 4 *)
let qf        = (n_threads - 1) * quota + pool    (* = 13 cycles *)

type thread = { tname : string; prog : Isa.t array; tol_ns : int }

(* ===== combined admission at a given clock ===== *)
let admit ~mhz ~period_ns (threads : thread list) =
  let jitter_ns = qf * period_ns in
  Printf.printf "\n==== Four-thread admission @ %d MHz (period %d ns) ====\n" mhz period_ns;
  Printf.printf "   proven worst-case cross-thread fire jitter = QF*%d = %d*%d = %d ns\n"
    period_ns qf period_ns jitter_ns;
  Printf.printf "   %-10s  %-28s  %7s  %7s  %9s  %s\n"
    "thread" "workload" "tol(ns)" "jit(ns)" "A2 slack" "verdict";
  Printf.printf "   %s\n" (String.make 78 '-');
  let all_ok = ref true in
  let reasons = ref [] in
  List.iteri (fun t th ->
      let a2_ok, slack, reactive = certify_a2 th.prog in
      let iso_ok = jitter_ns <= th.tol_ns in
      let ok = a2_ok && iso_ok in
      if not ok then begin
        all_ok := false;
        let why =
          if not a2_ok then
            Printf.sprintf "Thread %d (%s): A2 runway FAILS (not produced in time)" t th.tname
          else
            Printf.sprintf
              "Thread %d (%s): worst-case jitter %d ns > declared tolerance %d ns (short by %d ns)"
              t th.tname jitter_ns th.tol_ns (jitter_ns - th.tol_ns)
        in
        reasons := why :: !reasons
      end;
      let slack_s = match slack with
        | None -> "n/a"
        | Some s -> Printf.sprintf "%d clk%s" s (if reactive then "*" else "") in
      Printf.printf "   t%-9d  %-28s  %7d  %7d  %9s  %s\n"
        t th.tname th.tol_ns jitter_ns slack_s
        (if ok then "OK" else "REJECT");
    ) threads;
  Printf.printf "   %s\n" (String.make 78 '-');
  if !all_ok then
    Printf.printf "   RESULT: ACCEPTED -- all four threads meet A2 and tolerate %d ns of cross-thread jitter.\n" jitter_ns
  else begin
    Printf.printf "   RESULT: REJECTED --\n";
    List.iter (fun r -> Printf.printf "     - %s\n" r) (List.rev !reasons)
  end;
  !all_ok

(* ===== representative four-thread workloads (schedulable firmwares) ===== *)
(* Thread 0: UART-8N1 @115200 (bit ~8680 ns; half-bit sampling margin ~4340 ns). *)
let uart = Isa.[| load 0x55; setc ~counter:0 7;
                  set ~pin:0 ~delay:434 Low;
                  shift ~pin:0 ~delay:434 ();
                  brnz ~counter:0 ~target:3;
                  set ~pin:0 ~delay:434 High |]
(* Thread 1: SPI mode-0, clocked data/clk pulses. *)
let spi  = Isa.[| load 0xB4; setc ~counter:0 7;
                  shift ~pin:3 ~delay:20 ();
                  set ~pin:4 ~delay:20 High;
                  set ~pin:4 ~delay:20 Low;
                  brnz ~counter:0 ~target:2 |]
(* Thread 2: PWM pulse train (rising, hold W, falling, hold P-W), looped. *)
let pwm  = Isa.[| load 0;
                  set ~pin:5 ~delay:1500 High;
                  set ~pin:5 ~delay:18500 Low;
                  setc ~counter:0 20;
                  brnz ~counter:0 ~target:1 |]
(* Thread 3: I2C-style clocked byte (SCL/SDA toggles), schedulable. *)
let i2c  = Isa.[| load 0xA3; setc ~counter:0 7;
                  shift ~pin:6 ~delay:25 ();
                  set ~pin:7 ~delay:25 High;
                  set ~pin:7 ~delay:25 Low;
                  brnz ~counter:0 ~target:2 |]

let cfg tol_pwm = [
  { tname = "UART-8N1 115200"; prog = uart; tol_ns = 4000 };   (* loose bit-sample margin *)
  { tname = "SPI mode-0";      prog = spi;  tol_ns = 1000 };
  { tname = "PWM pulse-width";  prog = pwm;  tol_ns = tol_pwm };(* the discriminating one *)
  { tname = "I2C clocked";     prog = i2c;  tol_ns = 2500 };
]

let () =
  Printf.printf "=== multicert: COMBINED four-thread timing-admission certificate ===\n";
  Printf.printf "    N=%d threads, QUOTA=%d, POOL=%d  =>  proven jitter bound QF=%d cycles\n"
    n_threads quota pool qf;
  Printf.printf "    (bound: formal/temporal_isolation_z3.py; A2: test/schedcert model)\n";

  let fails = ref 0 in
  let expect name got want =
    Printf.printf ">>> %s: %s (expected %s)\n" name
      (if got then "ACCEPTED" else "REJECTED")
      (if want then "ACCEPTED" else "REJECTED");
    if got <> want then incr fails in

  (* 1. GENEROUS PWM tolerance (2000 ns) -- ACCEPTED at both clocks. *)
  Printf.printf "\n--- Config A: PWM tolerance 2000 ns (generous) ---\n";
  expect "Config A @50MHz" (admit ~mhz:50 ~period_ns:20 (cfg 2000)) true;
  expect "Config A @40MHz" (admit ~mhz:40 ~period_ns:25 (cfg 2000)) true;

  (* 2. TIGHT PWM tolerance (200 ns) -- REJECTED at both clocks (200 < 260 < 325). *)
  Printf.printf "\n--- Config B: PWM tolerance 200 ns (tight) ---\n";
  expect "Config B @50MHz" (admit ~mhz:50 ~period_ns:20 (cfg 200)) false;
  expect "Config B @40MHz" (admit ~mhz:40 ~period_ns:25 (cfg 200)) false;

  (* 3. BORDERLINE PWM tolerance (300 ns) -- ACCEPTED @50MHz (260<=300) but
        REJECTED @40MHz (325>300): the certificate is CLOCK-aware, not a fixed
        "13 cycles" slogan. This is the point of the feature. *)
  Printf.printf "\n--- Config C: PWM tolerance 300 ns (borderline -- clock-dependent) ---\n";
  expect "Config C @50MHz" (admit ~mhz:50 ~period_ns:20 (cfg 300)) true;
  expect "Config C @40MHz" (admit ~mhz:40 ~period_ns:25 (cfg 300)) false;

  if !fails = 0 then
    Printf.printf "\nmulticert: all admission verdicts match the proven QF*period vs declared tolerance.\n"
  else (Printf.eprintf "\nmulticert: %d verdict(s) WRONG\n" !fails; exit 1)
