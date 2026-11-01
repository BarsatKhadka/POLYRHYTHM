(* dsl.ml -- a tiny synchronous protocol DSL and its two meanings.

   A protocol is *declared* as timed statements; there are two independent routes
   to its meaning:
     - [interp]  : the DENOTATION -- the edge schedule computed directly from the
                   DSL (agreement 1, "what the language means").
     - [compile] : lowering to the appointment ISA (Isa.t array), executed by the
                   emulator (agreement 2, "compilation preserves it").
   The test asserts  Emu.run (compile p) = interp p.

   Beyond UART, the language now expresses clocked (SPI, via [Config] shift
   direction/width + a clocked loop) and reactive (I2C clock-stretch, via [Wait])
   protocols -- so breadth is at the *language* level, not just the ISA. *)

type pin = int

type stmt =
  | Load_byte of int
  | Config of int * int             (* cfg register index, value *)
  | Drive of pin * Emu.lvl * int    (* hold [pin] at level for [delay] cycles *)
  | Shift_out of pin * int          (* emit one bit (dir/width per Config), hold *)
  | Wait of pin * int               (* reactive: stall until [pin] reaches level  *)
  | Loop of int * stmt list         (* repeat body [n] times                      *)

let value_of_lvl = function
  | Emu.L0 -> Isa.Low | Emu.L1 -> Isa.High | Emu.Lz -> Isa.HiZ

(* ---- compile: DSL -> appointment ISA (residualisation) ---- *)
let compile (stmts : stmt list) : Isa.t array =
  let out = ref [] and n = ref 0 in
  let emit i = out := i :: !out; incr n in
  let rec go = function
    | Load_byte b -> emit (Isa.load b)
    | Config (reg, v) -> emit (Isa.set_cfg ~reg v)
    | Drive (pin, lvl, d) -> emit (Isa.set ~pin ~delay:d (value_of_lvl lvl))
    | Shift_out (pin, d) -> emit (Isa.shift ~pin ~delay:d ())
    | Wait (pin, level) -> emit (Isa.waitpin ~pin ~level)
    | Loop (cnt, body) ->
      emit (Isa.setc ~counter:0 (cnt - 1));
      let target = !n in
      List.iter go body;
      emit (Isa.brnz ~counter:0 ~target)
  in
  List.iter go stmts;
  Array.of_list (List.rev !out)

(* ---- interp: the denotational meaning, computed directly from the DSL ----
   Mirrors the emulator's shift (direction/width) and wait semantics so the two
   routes to meaning can be compared exactly. *)
let interp ?(input = fun _ _ -> true) (stmts : stmt list) : Emu.event list =
  let now = ref 0 and sh = ref 0 and evs = ref [] in
  let msb = ref false and width = ref 8 in
  let emit pin v = evs := { Emu.t = !now; pin; v } :: !evs in
  let rec go = function
    | Load_byte b -> sh := b
    | Config (reg, v) ->
      if reg = Emu.cfg_shiftdir then msb := (v <> 0)
      else if reg = Emu.cfg_shiftwidth then width := (if v = 0 then 8 else v)
    | Drive (pin, lvl, d) -> emit pin lvl; now := !now + d
    | Shift_out (pin, d) ->
      let bit = if !msb then (!sh lsr (!width - 1)) land 1 else !sh land 1 in
      emit pin (if bit = 1 then Emu.L1 else Emu.L0);
      sh := if !msb then (!sh lsl 1) land ((1 lsl !width) - 1) else !sh lsr 1;
      now := !now + d
    | Wait (pin, level) ->
      let want = level = 1 in
      let guard = ref 0 in
      while input pin !now <> want && !guard < 100_000 do incr now; incr guard done
    | Loop (cnt, body) -> for _ = 1 to cnt do List.iter go body done
  in
  List.iter go stmts;
  List.rev !evs
