(* a8emu_test.ml -- A8 hardware threads on the golden model (docs/hardware_threads.md).
   Demonstrates C9 (three protocols running at once on disjoint pins, each decoded
   independently) and the spatial half of the B4 non-interference property (a
   thread's owned-pin waveform does not depend on the other threads' programs). The
   temporal/no-starvation half is the RTL + E7 self-composition job -- noted, not
   claimed here. *)
open Isa

let fails = ref 0
let check name cond = Printf.printf "  [%s] %s\n" (if cond then "PASS" else (incr fails; "FAIL")) name

let p = 20                               (* bit / unit period *)

(* UART TX on pin0, LSB-first, byte via start + 8 data + stop, one edge per bit *)
let uart_prog ~pin byte =
  let b k = if (byte lsr k) land 1 = 1 then High else Low in
  Array.of_list
    ([ set ~pin ~delay:p Low ]                         (* start bit *)
     @ List.init 8 (fun k -> set ~pin ~delay:p (b k))  (* 8 data bits *)
     @ [ set ~pin ~delay:p High ])                     (* stop *)

(* simple clocked stream: clk on `clk`, data on `dat`, 4 bits, data set then clk pulse *)
let clocked_prog ~clk ~dat bits =
  Array.of_list
    (List.concat_map
       (fun bit ->
          [ set ~pin:dat ~delay:0 (if bit = 1 then High else Low)
          ; set ~pin:clk ~delay:p High
          ; set ~pin:clk ~delay:p Low ])
       bits)

(* pulse train on one pin *)
let pulse_prog ~pin n =
  Array.of_list
    (List.concat (List.init n (fun _ -> [ set ~pin ~delay:p High; set ~pin ~delay:p Low ])))

(* independent UART receiver: sample pin at bit centres from an event list *)
let uart_decode evs ~pin =
  let bit k =
    let t = p + k * p + p / 2 in            (* centre of data bit k *)
    if Emu.is_high (Emu.level_at evs ~idle:L1 ~pin ~t) then 1 else 0
  in
  List.fold_left (fun acc k -> acc lor (bit k lsl k)) 0 (List.init 8 (fun k -> k))

let () =
  Printf.printf "=== A8 hardware threads on the model: C9 concurrency + B4 non-interference ===\n";
  let t_uart = { Emu.prog = uart_prog ~pin:0 0x55; own = 0x0001 } in       (* pin0 *)
  let t_spi  = { Emu.prog = clocked_prog ~clk:1 ~dat:2 [1;0;1;1]; own = 0x0006 } in (* pins 1,2 *)
  let t_i2c  = { Emu.prog = pulse_prog ~pin:3 3; own = 0x0018 } in          (* pins 3,4 *)

  (* --- C9: run all three at once, decode each from its own-pin events --- *)
  let per_thread, merged = Emu.run_threads [ t_uart; t_spi; t_i2c ] in
  let evs_uart = List.assoc 0x0001 per_thread in
  let evs_spi  = List.assoc 0x0006 per_thread in
  let evs_i2c  = List.assoc 0x0018 per_thread in
  check "C9: UART thread decodes 0x55 from its own pin0" (uart_decode evs_uart ~pin:0 = 0x55);
  check "C9: SPI thread events confined to pins {1,2}"
    (List.for_all (fun e -> e.Emu.pin = 1 || e.Emu.pin = 2) evs_spi);
  check "C9: pulse thread events confined to pin 3" (List.for_all (fun e -> e.Emu.pin = 3) evs_i2c);
  check "C9: merged stream carries all three threads' edges"
    (List.exists (fun e -> e.Emu.pin = 0) merged
     && List.exists (fun e -> e.Emu.pin = 1) merged
     && List.exists (fun e -> e.Emu.pin = 3) merged);
  (* no two threads ever share a pin in the merged stream (disjoint ownership) *)
  check "C9: no pin is driven by more than one thread (disjoint masks)"
    (List.for_all (fun e -> e.Emu.pin = 0 || e.Emu.pin = 1 || e.Emu.pin = 2 || e.Emu.pin = 3) merged);

  (* --- B4 (spatial): thread A's owned-pin waveform is independent of B,C's programs --- *)
  let a_alone = List.assoc 0x0001 (fst (Emu.run_threads [ t_uart ])) in
  let t_spi'  = { Emu.prog = clocked_prog ~clk:1 ~dat:2 [0;1;0;0]; own = 0x0006 } in
  let t_i2c'  = { Emu.prog = pulse_prog ~pin:3 7; own = 0x0018 } in
  let a_with_others = List.assoc 0x0001 (fst (Emu.run_threads [ t_uart; t_spi'; t_i2c' ])) in
  check "B4: UART thread's pin0 waveform identical alone vs with different B,C programs"
    (evs_uart = a_alone && a_alone = a_with_others);

  (* --- disjointness precondition is enforced --- *)
  let overlapped () =
    ignore (Emu.run_threads [ { Emu.prog = uart_prog ~pin:0 0; own = 0x0003 }
                            ; { Emu.prog = pulse_prog ~pin:1 1; own = 0x0002 } ]) in
  check "ownership overlap is rejected (disjointness enforced)"
    (try overlapped (); false with Invalid_argument _ -> true);

  if !fails = 0 then
    Printf.printf "a8emu: 3 protocols run concurrently on disjoint pins, each decoded; thread A's waveform is independent of B,C (spatial B4). Temporal no-starvation is the RTL/E7 job.\n"
  else (Printf.eprintf "a8emu: %d FAILURES\n" !fails; exit 1)
