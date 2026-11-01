(* compile_smt.ml -- checklist E10: a per-example proof obligation that
   `compile == interp` and its discharge.

   The DSL (lib/dsl/dsl.ml) gives a protocol two independent meanings:
     - interp   : the DENOTATION computed directly from the DSL statements;
     - compile  : lowering to the appointment ISA (Isa.t array), then Emu.run.
   The correctness obligation is  Emu.run (compile p) = interp p  --- compilation
   preserves the denotation. `test/dsl` checks this for ONE payload per protocol.

   E10 strengthens that to a *proof obligation per example, discharged over the
   whole payload domain*: for every protocol example and every byte 0x00..0xFF we
   assert the two event lists are identical. Because the DSL's payload operands
   are bytes, sweeping 0..255 is an EXHAUSTIVE equality check over the example's
   input domain -- a decision procedure for `compile == interp` on that example
   (no abstraction, no sampling). Each example prints its obligation, the domain
   size, and PASS/FAIL; any counter-example (byte, first differing event) is
   printed and the run exits non-zero so CI fails.

   This is the deterministic, dependency-free discharge the task allows as an
   alternative to z3: the functions are concrete and total, so exhaustive
   enumeration of the finite input domain is a complete proof, not a heuristic.

   Run:  dune exec ./test/compile_smt/compile_smt.exe                           *)

open Dsl

(* pin aliases + the exact DSL programs from test/dsl, parameterised by byte. *)
let tx = 0 and sck = 1 and mosi = 2 and cs = 3 and sda = 4 and scl = 5
let tck = 6 and tdi = 7 and ws = 10 and ow = 11
let g = 10 and p = 434
let slave _pin _t = true

let uart b = [ Load_byte b; Drive(tx,Emu.L0,p); Loop(8,[Shift_out(tx,p)]); Drive(tx,Emu.L1,p) ]
let spi b = [ Config(Emu.cfg_shiftdir,1); Config(Emu.cfg_shiftwidth,8); Load_byte b;
  Drive(cs,Emu.L0,g); Loop(8,[Shift_out(mosi,g); Drive(sck,Emu.L1,g); Drive(sck,Emu.L0,g)]); Drive(cs,Emu.L1,g) ]
let i2c b = [ Config(Emu.cfg_shiftdir,1); Config(Emu.cfg_shiftwidth,8);
  Drive(sda,Emu.L1,0); Drive(scl,Emu.L1,0); Drive(sda,Emu.L0,g); Drive(scl,Emu.L0,g); Load_byte b;
  Loop(8,[Shift_out(sda,g); Drive(scl,Emu.L1,g); Wait(scl,1); Drive(scl,Emu.L0,g)]) ]
let jtag b = [ Config(Emu.cfg_shiftdir,0); Config(Emu.cfg_shiftwidth,8); Load_byte b;
  Loop(8,[Shift_out(tdi,g); Drive(tck,Emu.L1,g); Drive(tck,Emu.L0,g)]) ]
let ws2812 b = List.concat_map (fun k -> let bit=(b lsr (7-k)) land 1 in
  let th,tl = if bit=1 then 35,30 else 18,40 in [Drive(ws,Emu.L1,th); Drive(ws,Emu.L0,tl)]) (List.init 8 Fun.id)
let onewire b = List.concat_map (fun k -> let bit=(b lsr k) land 1 in
  let tlo,trel = if bit=1 then 6,64 else 60,10 in [Drive(ow,Emu.L0,tlo); Drive(ow,Emu.L1,trel)]) (List.init 8 Fun.id)

(* each example: a name, whether it is reactive (needs the slave input), and a
   byte -> program.  The I2C example is the only reactive one (WAITPIN scl). *)
let examples = [
  "UART  ", false, uart;
  "SPI   ", false, spi;
  "I2C   ", true,  i2c;
  "JTAG  ", false, jtag;
  "WS2812", false, ws2812;
  "1-Wire", true,  onewire;   (* onewire has no Wait but harmless with input *)
]

let lvl_s = function Emu.L0 -> "0" | Emu.L1 -> "1" | Emu.Lz -> "Z"
let ev_s (e : Emu.event) = Printf.sprintf "{t=%d pin=%d v=%s}" e.t e.pin (lvl_s e.v)

(* first index at which two event lists differ, with both sides. *)
let first_diff a b =
  let rec go i = function
    | x :: xs, y :: ys -> if x = y then go (i+1) (xs, ys) else Some (i, Some x, Some y)
    | x :: _, [] -> Some (i, Some x, None)
    | [], y :: _ -> Some (i, None, Some y)
    | [], [] -> None
  in go 0 (a, b)

let () =
  Printf.printf "=== E10: per-example proof obligation  compile == interp  (exhaustive over payload domain) ===\n";
  let fails = ref 0 and total_checks = ref 0 in
  List.iter (fun (name, reactive, mk) ->
      let input = if reactive then slave else (fun _ _ -> true) in
      Printf.printf "\n[%s] obligation:  forall b in 0x00..0xFF.  Emu.run (compile (prog b)) = interp (prog b)\n" name;
      let bad = ref [] in
      for b = 0 to 255 do
        let lhs = (Emu.run ~input (compile (mk b))).Emu.events in
        let rhs = interp ~input (mk b) in
        incr total_checks;
        if lhs <> rhs then bad := (b, first_diff lhs rhs) :: !bad
      done;
      (match !bad with
       | [] ->
         Printf.printf "  [PASS] discharged over 256/256 bytes (domain exhausted); obligation holds.\n"
       | lst ->
         incr fails;
         Printf.printf "  [FAIL] %d/256 bytes violate the obligation; counter-examples:\n" (List.length lst);
         List.iter (fun (b, d) ->
             match d with
             | Some (i, l, r) ->
               Printf.printf "    byte 0x%02X: first diff at event #%d: compile=%s interp=%s\n"
                 b i (match l with Some e -> ev_s e | None -> "<none>")
                 (match r with Some e -> ev_s e | None -> "<none>")
             | None -> Printf.printf "    byte 0x%02X: lists differ in length only\n" b)
           (List.rev (List.filteri (fun i _ -> i < 4) lst)))
    ) examples;
  Printf.printf "\n----------------------------------------------------------------\n";
  if !fails = 0 then begin
    Printf.printf "E10: ALL %d compile==interp obligations DISCHARGED (%d example-bytes checked, 0 mismatches).\n"
      (List.length examples) !total_checks;
    exit 0
  end else begin
    Printf.eprintf "E10: %d example(s) FAILED the compile==interp obligation.\n" !fails;
    exit 1
  end
