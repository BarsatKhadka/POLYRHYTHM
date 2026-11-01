(* a3emu_test.ml -- A3 input appointments on the golden model (emulator). Proves the
   SAMPLE and TSTAMP primitives behave, and that a UART RX byte and a 1-Wire-style
   read slot are recovered from appointments ALONE (no protocol-specific logic) --
   the A3 "done" bar, on the model. The RTL differential + SoC testbench follow. *)
open Isa

let fails = ref 0
let check name cond = Printf.printf "  [%s] %s\n" (if cond then "PASS" else (incr fails; "FAIL")) name

(* ---- 1. basic SAMPLE: wait-then-capture a static level ---- *)
let () =
  Printf.printf "=== A3 input appointments on the emulator (golden model) ===\n";
  (* pin2 high, pin3 low, forever *)
  let stim pin _t = pin = 2 in
  (* load 40 (delay); sample pins {2,3} -> now=40, capture pin2=1 pin3=0 = 0b0100 = 4 *)
  let prog = [| load 40; sample ~mask:0b1100 () |] in
  let r = Emu.run ~input:stim prog in
  check "SAMPLE: wait 40 then capture {pin2=1,pin3=0} = 0x4"
    (r.Emu.captures = [ (1, 0b0100) ])

(* ---- 2. TSTAMP: record the time of the next edge ---- *)
let () =
  (* pin1 rises at t=50 (low before, high from 50) *)
  let stim pin t = if pin = 1 then t >= 50 else true in
  let prog = [| tstamp ~pin:1 ~edge:Rising () |] in
  let r = Emu.run ~input:stim prog in
  check "TSTAMP: next rising edge on pin1 recorded at t=50" (r.Emu.captures = [ (2, 50) ]);
  (* falling edge: pin1 high until 77 then low *)
  let stim2 pin t = if pin = 1 then t < 77 else true in
  let r2 = Emu.run ~input:stim2 [| tstamp ~pin:1 ~edge:Falling () |] in
  check "TSTAMP: next falling edge on pin1 recorded at t=77" (r2.Emu.captures = [ (2, 77) ])

(* ---- 3. UART RX recogniser: recover a byte from samples at bit centres ---- *)
let () =
  let byte = 0xB4 in                 (* 0b10110100, LSB-first on the wire *)
  let p = 20 in                      (* bit period *)
  let t0 = 100 in                    (* start bit falls here *)
  (* 8N1 on pin0: idle high; [t0,t0+p) start low; 8 data bits; then stop high *)
  let uart pin t =
    if pin <> 0 then true
    else if t < t0 then true
    else if t < t0 + p then false
    else if t < t0 + p + 8 * p then (byte lsr ((t - t0 - p) / p)) land 1 = 1
    else true
  in
  (* Program: advance to the first bit centre (t0 + p + p/2 = 130), sample pin0,
     then +p each subsequent sample. 8 samples, LSB-first. *)
  let first = t0 + p + p / 2 in      (* 130 *)
  let prog =
    Array.concat
      (List.mapi
         (fun i () -> [| load (if i = 0 then first else p); sample ~mask:0b1 () |])
         (List.init 8 (fun _ -> ())))
  in
  let r = Emu.run ~input:uart prog in
  let bits = List.map (fun (_, v) -> v land 1) r.Emu.captures in
  check "UART RX: 8 samples captured" (List.length bits = 8);
  let recovered = List.fold_left (fun (acc, k) b -> (acc lor (b lsl k), k + 1)) (0, 0) bits |> fst in
  Printf.printf "    captured bits (LSB-first) = [%s] -> byte 0x%02X\n"
    (String.concat ";" (List.map string_of_int bits)) recovered;
  check "UART RX: recovered byte = 0xB4 from appointments alone" (recovered = byte)

(* ---- 4. 1-Wire-style read slot: master pulls low, releases, samples the bit ---- *)
let () =
  (* device holds the line low for a '0' bit through the sample window, high for '1'.
     Model a '1': line returns high by the read instant. Sample at slot+15. *)
  let onewire pin t = if pin = 5 then (t >= 112) else true in  (* low until 112 (a '1' read) *)
  let prog = [| load 115; sample ~mask:(1 lsl 5) () |] in       (* sample pin5 at t=115 *)
  let r = Emu.run ~input:onewire prog in
  check "1-Wire read slot: sample pin5 at t=115 -> high ('1' bit)"
    (r.Emu.captures = [ (1, 1 lsl 5) ])

let () =
  if !fails = 0 then
    Printf.printf "a3emu: SAMPLE + TSTAMP + UART-RX byte + 1-Wire read slot all recovered from the one ISA (A3 model).\n"
  else (Printf.eprintf "a3emu: %d FAILURES\n" !fails; exit 1)
