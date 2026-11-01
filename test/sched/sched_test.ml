(* sched_test.ml -- agreement 4, at the model level: the no-underrun condition.

   The appointment queue is fed by the sequencer (one appointment every [i]
   cycles, i = instructions-per-bit) and drained by the time base (one every [c]
   cycles, c = cycles-per-bit).  architecture.md S6a / EDF schedulability says the
   wire never stalls iff  i <= c.  Here we *check that this bound is tight*: over
   an exhaustive sweep, the queue underruns (a fire arrives with an empty queue)
   exactly when i > c, and never when i <= c; and occupancy is always within the
   finite depth.  This is the property the SymbiYosys k-induction proof will then
   discharge on the RTL itself. *)

let fails = ref 0
let check name cond = if not cond then (Printf.eprintf "FAIL: %s\n" name; incr fails)

(* cycle-accurate occupancy model. produce-before-consume within a cycle.
   returns (ever_underran, max_occupancy). *)
let simulate ~i ~c ~depth ~prefill ~cycles =
  let occ = ref (min prefill depth) in
  let underran = ref false and maxocc = ref !occ in
  for t = 1 to cycles do
    if t mod i = 0 && !occ < depth then incr occ;       (* sequencer issues *)
    if !occ > !maxocc then maxocc := !occ;
    if t mod c = 0 then
      if !occ <= 0 then underran := true else decr occ  (* time base fires *)
  done;
  (!underran, !maxocc)

let () =
  let depth = 16 and cycles = 200_000 and prefill = 4 in
  let schedulable_ok = ref true and tight = ref true and bounded = ref true in
  for i = 1 to 12 do
    for c = 1 to 12 do
      let underran, maxocc = simulate ~i ~c ~depth ~prefill ~cycles in
      if maxocc > depth then bounded := false;
      if i <= c && underran then schedulable_ok := false;   (* must NOT underrun *)
      if i > c && not underran then tight := false           (* violating MUST break *)
    done
  done;
  check "i<=c : queue never underruns (sufficient)" !schedulable_ok;
  check "i>c  : queue always underruns (condition is tight / necessary)" !tight;
  check "occupancy always within finite depth" !bounded;
  if !fails = 0 then
    Printf.printf
      "sched: over 144 (i,c) cases x %d cycles, no-underrun <=> i<=c, occupancy<=%d. Condition verified tight.\n"
      cycles depth
  else (Printf.eprintf "sched: %d FAILED\n" !fails; exit 1)
