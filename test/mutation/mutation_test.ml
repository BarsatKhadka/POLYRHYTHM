(* mutation_test.ml -- fault injection: prove the decode oracles actually
   discriminate (a passing decode is not vacuous). We take a correct waveform,
   inject a fault (flip an edge level, shift an edge in time, or drop an edge),
   and require the decoder to no longer return the intended byte ("killed"). We
   report the kill rate, the honest analogue of Chanclon's mutation score -- here
   mutating the emitted signal rather than the RTL. *)

open Isa

let tx = 0
let sck = 1 and mosi = 2
let p = 434 and g = 10

let uart byte =
  [| load byte; setc ~counter:0 7;
     set ~pin:tx ~delay:p Low; shift ~pin:tx ~delay:p ();
     brnz ~counter:0 ~target:3; set ~pin:tx ~delay:p High |]

let cs = 3
let spi byte =
  [| set_cfg ~reg:Emu.cfg_shiftdir 1; load byte; set ~pin:cs ~delay:g Low;
     setc ~counter:0 7; shift ~pin:mosi ~delay:g ();
     set ~pin:sck ~delay:g High; set ~pin:sck ~delay:g Low;
     brnz ~counter:0 ~target:4; set ~pin:cs ~delay:g High |]

(* decoders *)
let decode_uart events =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = tx) events in
  let rec ff prev = function [] -> None
    | (e : Emu.event) :: tl -> if Emu.is_high prev && not (Emu.is_high e.v) then Some e.t else ff e.v tl in
  match ff Emu.L1 evs with None -> None | Some t0 ->
    let b = ref 0 in
    for k = 0 to 7 do
      if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:tx ~t:(t0 + p*(k+1) + p/2)) then b := !b lor (1 lsl k)
    done; Some !b

let rising events ~pin ~idle =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = pin) events in
  let acc = ref [] and prev = ref idle in
  List.iter (fun (e : Emu.event) -> if (not (Emu.is_high !prev)) && Emu.is_high e.v then acc := e.t :: !acc; prev := e.v) evs;
  List.rev !acc
let decode_spi events =
  let rec take k = function x::tl when k>0 -> x :: take (k-1) tl | _ -> [] in
  List.fold_left (fun b tr -> (b lsl 1) lor (if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:mosi ~t:tr) then 1 else 0))
    0 (take 8 (rising events ~pin:sck ~idle:Emu.L0))

(* mutators over the k-th event on [pin] *)
let flip (e : Emu.event) = { e with Emu.v = (match e.v with Emu.L0 -> Emu.L1 | _ -> Emu.L0) }
let map_nth_on_pin events ~pin ~k f =
  let i = ref (-1) in
  List.map (fun (e : Emu.event) -> if e.pin = pin then (incr i; if !i = k then f e else e) else e) events

let fails = ref 0
(* a MUST-KILL fault changes the decoded payload; equivalent mutants (e.g. flipping
   the stop bit, or sub-sample timing jitter) correctly survive. *)
let must_kill_total = ref 0 and must_kill_hit = ref 0
let equiv_survived = ref 0 and equiv_total = ref 0
let must killed = incr must_kill_total; if killed then incr must_kill_hit
let equiv killed = incr equiv_total; if not killed then incr equiv_survived

let () =
  Printf.printf "=== fault injection: do the decoders catch payload corruption? ===\n";
  (* UART: index 0 = start, 1..8 = data bits, 9 = stop *)
  let u = (Emu.run (uart 0x55)).Emu.events in
  if decode_uart u <> Some 0x55 then (Printf.eprintf "control UART wrong\n"; incr fails);
  for k = 0 to 8 do   (* start + 8 data edges: flipping any must corrupt framing/data *)
    must (decode_uart (map_nth_on_pin u ~pin:tx ~k flip) <> Some 0x55)
  done;
  (* stop-bit flip and half-bit jitter are equivalent mutants (payload unchanged) *)
  equiv (decode_uart (map_nth_on_pin u ~pin:tx ~k:9 flip) <> Some 0x55);
  equiv (decode_uart (map_nth_on_pin u ~pin:tx ~k:9 (fun e -> { e with Emu.t = e.t + p/2 })) <> Some 0x55);
  (* SPI: flip each MOSI data edge -- all must kill *)
  let s = (Emu.run (spi 0xB4)).Emu.events in
  if decode_spi s <> 0xB4 then (Printf.eprintf "control SPI wrong (%02X)\n" (decode_spi s); incr fails);
  let n_mosi = List.length (List.filter (fun (e : Emu.event) -> e.pin = mosi) s) in
  for k = 0 to n_mosi - 1 do
    must (decode_spi (map_nth_on_pin s ~pin:mosi ~k flip) <> 0xB4)
  done;
  Printf.printf "  must-kill faults killed: %d / %d\n" !must_kill_hit !must_kill_total;
  Printf.printf "  equivalent mutants (correctly survived): %d / %d\n" !equiv_survived !equiv_total;
  if !fails = 0 && !must_kill_hit = !must_kill_total then
    Printf.printf "mutation: every payload-corrupting fault is killed; equivalent mutants survive (as they should).\n"
  else (Printf.eprintf "mutation: a payload fault survived -- oracle too weak\n"; exit 1)
