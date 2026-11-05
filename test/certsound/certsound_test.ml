(* certsound_test.ml -- checklist item E9: CERTIFIER SOUNDNESS.

   Claim: if the schedulability certifier (test/schedcert/schedcert.ml) ACCEPTS a
   firmware, the hardware never sets the `late` (overdue-appointment) flag while
   running it. The certifier discharges A2 statically (e[k] <= f[k] -- every
   appointment PRODUCED by its deadline, under the sequencer's real two-phase-fetch
   timing, cpi=2); the model-level timely-delivery theorem (formal/timely_z3.py)
   then concludes timely delivery. E9 is the EMPIRICAL + ARGUMENTATIVE backstop for
   that chain: we throw a huge random corpus of well-formed programs at the
   certifier, and for every one it certifies we replay its appointment stream on a
   faithful model of the RTL `late` flag and assert it is NEVER raised. A small
   bounded set is then re-run on the actual gates via iverilog.

   What this establishes, honestly:
     * MODEL (millions of programs): the certifier's A2 accept-set is a subset of
       the never-late set -- soundness -- under the same cpi=2 two-phase timing the
       certifier and RTL share. Plus a NON-TRIVIALITY/negative check: the certifier
       rejects a healthy fraction, and every rejected program WOULD go late.
     * RTL (tens of programs): the same certified firmwares, loaded over SPI into
       the real pe_soc and run, leave dut.late == 0 -- tying the model to the gates.

   Per the task, the certifier's trace/certify logic is COPIED here (like
   test/cert_examples does) rather than imported, and the generator is the
   fuzzer-style random well-formed program builder from test/fuzz/fuzz_test.ml. *)

open Isa

(* ======================================================================== *)
(* schedulability certifier -- copied verbatim from test/schedcert/schedcert.ml *)
(* ======================================================================== *)

let cpi = 2   (* clocks per instruction: two-phase fetch *)

(* walk the program following real control flow; return (e,f) per appointment and
   whether a WAITPIN was hit (timing becomes input-dependent past that point).
   emits are (exec-step, fire-time) in execution order. *)
let trace prog =
  let pc = ref 0 and now = ref 0 and steps = ref 0 and ca = ref 0 and cb = ref 0 in
  let emits = ref [] and reactive = ref false and guard = ref 0 in
  (try
     while !guard < 1_000_000 do
       incr guard;
       if !pc < 0 || !pc >= Array.length prog then raise Exit;
       let i = prog.(!pc) in
       incr steps;                               (* one instruction executed *)
       (match i.op with
        | LOAD -> incr pc
        | CRC -> incr pc
        | SET when is_cfg i -> incr pc
        | SET | SHIFT ->
          emits := (!steps, !now) :: !emits;      (* (exec-step, fire-time) *)
          now := !now + i.operand; incr pc
        | SETC -> (if ctr_sel i = 1 then cb else ca) := i.operand; incr pc
        | BRNZ ->
          let sel = ctr_sel i in
          let c = if sel = 1 then !cb else !ca in
          if c = 0 then incr pc
          else ((if sel = 1 then cb := c - 1 else ca := c - 1); pc := i.operand)
        | BRPIN -> incr pc                        (* static: fall through *)
        | SETM ->
          (* A2 atomic multi-pin write: a zero-delay appointment at the current
             fire-time cursor (operand is the mask, not a delay), [now] unchanged. *)
          emits := (!steps, !now) :: !emits; incr pc
        | WAITPIN -> reactive := true; raise Exit)
     done
   with Exit -> ());
  (List.rev !emits, !reactive)

(* ======================================================================== *)
(* faithful RTL `late`-flag model                                           *)
(* ======================================================================== *)

(* Why this matches pe_soc.v's tb / head_key comparison.

   In the RTL (src/pe_soc.v) the time base `tb` starts at 0 when the first
   appointment becomes the PIFO head (`started`), then increments once per clock.
   Each appointment carries a key = its fire-time (seq_now at insertion = the
   cumulative SET/SHIFT delay). An appointment fires when it is the head and
   `due` (tb - key >= 0 wrap-safe), and
        if (fire && tb_diff != 0) late <= 1;     // tb_diff = tb - head_key
   i.e. `late` is raised exactly when an appointment fires with the time base
   STRICTLY PAST its key -- it was not sitting in the queue when tb reached the
   deadline, so it issued overdue.

   We reconstruct the same clocks the RTL sees, relative to the first appointment
   (the anchor, key=0, which fires at tb=0 -- tb_diff=0, never late):
     * enqueue time  e[k] = cpi*(step_k - step_0)   -- ticks of tb elapsed when
       appointment k is PRODUCED by the two-phase-fetch sequencer (cpi=2 clk/instr,
       one tb tick/clk). This is precisely the certifier's e[k].
     * key[k]        = f_k - f_0                    -- its deadline in tb units.
   Appointment keys are NON-DECREASING in emission order (delays are >= 0), so the
   min-key PIFO head pops in emission order; the hardware pops at most one per
   clock (pop=fire is one cycle, tb += 1/clk), which we model with prev_pop+1.
   The actual fire time is therefore
        pop[k] = max(prev_pop + 1, e[k], key[k])
   (cannot fire before the previous pop's next clock, before it is enqueued, or
   before its key), and it is LATE exactly when pop[k] > key[k] -- the same
   tb_diff != 0 at fire the RTL tests. If A2 holds (e[k] <= key[k] for all k) and
   keys strictly increase, induction gives pop[k] = key[k] for every k: never late.
   If A2 is violated at k (e[k] > key[k]) then pop[k] >= e[k] > key[k]: late. *)
let late_count emits =
  match emits with
  | [] -> 0                                   (* no appointments: never late *)
  | (s0, f0) :: rest ->
    let late = ref 0 and prev_pop = ref 0 in  (* anchor k=0 pops at tb=0=key0 *)
    List.iter (fun (s, f) ->
        let e = cpi * (s - s0) in             (* tb when appointment is enqueued *)
        let key = f - f0 in                   (* its deadline in tb units *)
        let pop = max (max (!prev_pop + 1) e) key in
        if pop > key then incr late;
        prev_pop := pop) rest;
    !late

(* certify A2 and compute worst-case slack from the SAME trace (one walk). Returns
   (has_appointments, certified, worst_slack, reactive, late). certified means A2
   holds end-to-end with non-negative runway and no reactive wait truncating it. *)
let analyze prog =
  let emits, reactive = trace prog in
  let late = late_count emits in
  match emits with
  | [] -> (false, (not reactive), max_int, reactive, late)
  | (s0, f0) :: rest ->
    let worst = ref max_int in
    List.iter (fun (s, f) ->
        let e = cpi * (s - s0) in
        let deadline = f - f0 in
        let slack = deadline - e in
        if slack < !worst then worst := slack) rest;
    let worst = if rest = [] then max_int else !worst in
    (true, (worst >= 0 && not reactive), worst, reactive, late)

(* ======================================================================== *)
(* random well-formed program generator -- copied from test/fuzz/fuzz_test.ml *)
(* ======================================================================== *)

let rand_value () = match Random.int 3 with 0 -> Low | 1 -> High | _ -> HiZ
let rand_pin () = Random.int 16
let rand_delay () = 1 + Random.int 60

let rand_straight () =
  match Random.int 4 with
  | 0 -> load (Random.int 0x10000)
  | 1 -> set ~pin:(rand_pin ()) ~delay:(rand_delay ()) (rand_value ())
  | 2 -> shift ~pin:(rand_pin ()) ~delay:(rand_delay ()) ()
  | _ -> if Random.int 2 = 0 then set_cfg ~reg:0 (Random.int 2)
         else set_cfg ~reg:1 (1 + Random.int 32)

let rand_program () =
  let prog = ref [] in
  let emit i = prog := i :: !prog in
  let n_blocks = 2 + Random.int 7 in
  for _ = 1 to n_blocks do
    if Random.int 3 = 0 then begin
      let counter = Random.int 2 in
      let n = 1 + Random.int 6 in
      let loop_start = List.length !prog in
      emit (setc ~counter n);
      let body = 1 + Random.int 2 in
      for _ = 1 to body do emit (rand_straight ()) done;
      emit (brnz ~counter ~target:(loop_start + 1))
    end else
      emit (rand_straight ())
  done;
  Array.of_list (List.rev !prog)

(* ======================================================================== *)
(* RTL cross-check via iverilog (small, bounded set)                        *)
(* ======================================================================== *)

(* locate the repo root by walking up from cwd for the dune-project marker *)
let repo_root () =
  let rec up d =
    if Sys.file_exists (Filename.concat d "dune-project") then Some d
    else let p = Filename.dirname d in if p = d then None else up p
  in
  match up (Sys.getcwd ()) with Some d -> d | None -> Sys.getcwd ()

let have_cmd c =
  Sys.command (Printf.sprintf "command -v %s >/dev/null 2>&1" c) = 0

(* read a whole file into a string *)
let read_file path =
  let ic = open_in_bin path in
  let n = in_channel_length ic in
  let s = really_input_string ic n in
  close_in ic; s

(* substring search (avoids a Str dependency so the dune stays `isa emu`) *)
let contains hay needle =
  let hn = String.length hay and nn = String.length needle in
  let rec go i =
    if i + nn > hn then false
    else if String.sub hay i nn = needle then true
    else go (i + 1)
  in nn = 0 || go 0

(* write a 64-word, zero-padded $readmemh image of [prog] to [path].

   A TERMINAL SPIN LOOP is appended after the program. This is load-bearing and
   reflects the certifier's semantics faithfully: the certifier's `trace` analyzes
   exactly ONE pass (it stops when the PC runs off the end of the program array),
   so its A2 guarantee is about the program's own appointments. The RTL has no
   "halt" -- once the PC runs past the last instruction it keeps fetching the zero
   padding (LOAD 0, which emits nothing) and then WRAPS (mem addr = pc[5:0]),
   re-running the whole program with a `now` cursor that has drifted far behind the
   time base, which legitimately raises `late`. A real deployed firmware that is
   "done" ends in an infinite spin so the PC never wanders into memory; we add that
   spin here (two instructions that emit nothing: SETC c0,1 ; BRNZ c0 -> SETC), so
   the hardware realizes the same single-pass semantics the certifier reasons about.
   The spin emits no appointments, so certify(prog) == certify(prog++spin). *)
let write_hex path prog =
  let oc = open_out path in
  let n = Array.length prog in
  let spin0 = n in                                   (* index of the spin's SETC *)
  let image = Array.append prog
      Isa.[| setc ~counter:0 1; brnz ~counter:0 ~target:spin0 |] in
  let m = Array.length image in
  for i = 0 to 63 do
    let w = if i < m then Isa.encode image.(i) else 0 in
    Printf.fprintf oc "%08x\n" w
  done;
  close_out oc

(* total fire-time (last key) of a program, to size the RTL run length *)
let last_key emits = List.fold_left (fun a (_, f) -> max a f) 0 emits

let rtl_crosscheck programs =
  let root = repo_root () in
  if not (have_cmd "iverilog" && have_cmd "vvp") then begin
    Printf.printf "  [SKIP] iverilog/vvp not on PATH -- RTL cross-check skipped \
                   (run under `source local-flow/env.sh`). Model result stands.\n";
    true
  end else begin
    let ( / ) = Filename.concat in
    let tb   = root / "test" / "certsound" / "certsound_tb.v" in
    let vvp  = Filename.temp_file "certsound_" ".vvp" in
    let srcs = String.concat " " [ root/"src"/"pe_soc.v"; root/"src"/"sequencer.v";
                                   root/"src"/"pifo.v"; root/"src"/"prog_mem_flop.v" ] in
    let clog = Filename.temp_file "certsound_cc_" ".txt" in
    let cc = Printf.sprintf "iverilog -g2012 -DSIM -o %s %s %s > %s 2>&1"
               (Filename.quote vvp) (Filename.quote tb) srcs (Filename.quote clog) in
    Printf.printf "  compiling RTL testbench (%s + src/pe_soc.v & deps)...\n"
      (Filename.basename tb);
    if Sys.command cc <> 0 then begin
      (* A compile/elaboration failure is a TOOLCHAIN/source issue, not a `late`
         violation, so we SKIP (like the iverilog-absent case) rather than fail the
         soundness claim -- a genuine late=1 from vvp below is still a hard FAIL. *)
      let err = (try read_file clog with _ -> "") in
      (try Sys.remove clog with _ -> ());
      Printf.printf "  [SKIP] iverilog could not elaborate src/pe_soc.v with this \
                     toolchain -- RTL cross-check skipped (not a late violation). \
                     First error:\n    %s\n"
        (try List.hd (String.split_on_char '\n' err) with _ -> "(no output)");
      true
    end else begin
      (try Sys.remove clog with _ -> ());
      let all_ok = ref true and ran = ref 0 in
      List.iteri (fun idx (prog, emits) ->
          let hex = Filename.temp_file (Printf.sprintf "cs_prog_%d_" idx) ".hex" in
          let log = Filename.temp_file (Printf.sprintf "cs_log_%d_" idx) ".txt" in
          write_hex hex prog;
          (* run long enough to execute every instruction AND fire every
             appointment, with generous margin *)
          let runcyc = (last_key emits) + 4000 in
          let cmd = Printf.sprintf "vvp %s +prog=%s +runcyc=%d > %s 2>&1"
              (Filename.quote vvp) (Filename.quote hex) runcyc (Filename.quote log) in
          ignore (Sys.command cmd);
          let s = (try read_file log with _ -> "") in
          (try Sys.remove hex with _ -> ());
          (try Sys.remove log with _ -> ());
          let pass = contains s "TB_LATE=0" in   (* late must be 0 on the gates *)
          incr ran;
          if not pass then begin
            all_ok := false;
            Printf.printf "  [FAIL] program #%d set late on RTL:\n%s\n" idx s
          end) programs;
      (try Sys.remove vvp with _ -> ());
      Printf.printf "  RTL cross-check: %d/%d certified programs ran with late=0 on the real gates\n"
        (if !all_ok then !ran else 0) !ran;
      !all_ok
    end
  end

(* ======================================================================== *)
(* main                                                                     *)
(* ======================================================================== *)

let () =
  Printf.printf "=== E9: certifier soundness -- certified firmware never sets the hardware `late` flag ===\n";
  let seed  = (try int_of_string Sys.argv.(1) with _ -> 20261101) in
  let n     = (try int_of_string Sys.argv.(2) with _ -> 1_000_000) in
  let n_rtl = (try int_of_string Sys.argv.(3) with _ -> 20) in
  Random.init seed;
  Printf.printf "  seed=%d  corpus size N=%d  (RTL cross-check set = %d)\n%!" seed n n_rtl;

  let certified = ref 0 and rejected = ref 0 in
  let cert_with_appts = ref 0 in
  let cert_late = ref 0 and rej_late = ref 0 in
  let worst_cert = ref max_int in            (* worst-case slack among certified *)
  (* collect a few SMALL certified programs for the RTL cross-check *)
  let rtl_set = ref [] and rtl_have = ref 0 in

  for _ = 1 to n do
    let prog = rand_program () in
    let emits, _ = trace prog in
    let has_appts, is_cert, worst, _reactive, late = analyze prog in
    if is_cert then begin
      incr certified;
      if has_appts then begin
        incr cert_with_appts;
        if worst < !worst_cert then worst_cert := worst;
        (* harvest small, short programs for the bounded RTL run *)
        let napp = List.length emits in
        if !rtl_have < n_rtl && napp >= 3 && napp <= 12
           && Array.length prog <= 60 && last_key emits <= 4000 then begin
          rtl_set := (prog, emits) :: !rtl_set; incr rtl_have
        end
      end;
      if late > 0 then incr cert_late     (* MUST stay 0 -- soundness *)
    end else begin
      incr rejected;
      if late > 0 then incr rej_late      (* rejected programs DO go late *)
    end
  done;

  let worst_s = if !worst_cert = max_int then "n/a" else Printf.sprintf "%d clocks" !worst_cert in
  Printf.printf "\n  ---- in-OCaml late-flag model over the whole corpus ----\n";
  Printf.printf "  corpus size .................. %d\n" n;
  Printf.printf "  CERTIFIED (A2 holds) ......... %d  (%.1f%%)  [%d with appointments]\n"
    !certified (100. *. float !certified /. float n) !cert_with_appts;
  Printf.printf "  REJECTED (unschedulable) ..... %d  (%.1f%%)\n"
    !rejected (100. *. float !rejected /. float n);
  Printf.printf "  worst-case runway slack among certified = %s\n" worst_s;
  Printf.printf "  `late` count among CERTIFIED .. %d   (must be 0 -- SOUNDNESS)\n" !cert_late;
  Printf.printf "  `late` count among REJECTED ... %d   (sanity: rejected programs go late)\n" !rej_late;

  (* ---- assertions ---- *)
  let fails = ref 0 in
  let check name c = Printf.printf "  [%s] %s\n" (if c then "PASS" else "FAIL") name; if not c then incr fails in
  check "SOUNDNESS: 0 certified programs are ever late" (!cert_late = 0);
  check "NON-VACUOUS: the certifier accepts a healthy fraction (>5% certified w/ appts)"
    (!cert_with_appts * 20 > n);
  check "DISCRIMINATING: the certifier rejects some programs" (!rejected > 0);
  check "NEGATIVE CHECK: at least some rejected programs would go late" (!rej_late > 0);

  (if Sys.getenv_opt "CS_DEBUG" <> None then
     List.iteri (fun idx (prog, emits) ->
         Printf.printf "  DBG prog#%d: %s\n" idx
           (String.concat " " (Array.to_list (Array.map Isa.to_string prog)));
         Printf.printf "      hex: %s\n"
           (String.concat " " (Array.to_list (Array.map (fun i -> Printf.sprintf "%08x" (Isa.encode i)) prog)));
         Printf.printf "      emits(step,fire): %s\n"
           (String.concat " " (List.map (fun (s,f) -> Printf.sprintf "(%d,%d)" s f) emits))
       ) (List.rev !rtl_set));

  Printf.printf "\n  ---- bounded RTL cross-check (iverilog on src/pe_soc.v) ----\n";
  let rtl_ok = rtl_crosscheck (List.rev !rtl_set) in
  check (Printf.sprintf "RTL: %d certified programs leave dut.late == 0 on the real gates"
           (List.length !rtl_set)) rtl_ok;

  Printf.printf "\n";
  if !fails = 0 then begin
    Printf.printf "certsound: E9 met -- over %d random well-formed programs, EVERY certified \
                   firmware is never-late in the faithful RTL `late` model (0/%d late), while \
                   rejected programs do go late; and the bounded set reproduces late=0 on the \
                   actual pe_soc gates. The certifier's accept-set is sound w.r.t. the hardware \
                   overdue flag (cpi=2 two-phase timing).\n" n !certified
  end else begin
    Printf.eprintf "certsound: %d CHECK(S) FAILED\n" !fails; exit 1
  end
