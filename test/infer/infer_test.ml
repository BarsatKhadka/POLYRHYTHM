(* infer_test.ml -- the INVERSE direction (framework.md S3), as running code.
   Capture an UNKNOWN UART line (the engine does not know the baud), recover the
   bit period from the inter-transition intervals (GCD -- every run is an integer
   number of bit times), then decode. Proves "observe -> infer -> read" on the
   real captured waveform, at a non-standard period to show it is genuinely
   inferred and not hard-coded. *)

let fails = ref 0
let check name cond =
  Printf.printf "  [%s] %s\n" (if cond then "PASS" else "FAIL") name;
  if not cond then incr fails

let tx = 0

(* a UART frame at an arbitrary [period], in the appointment ISA *)
let uart_prog ~period byte =
  Isa.[| load byte;
         setc ~counter:0 7;
         set ~pin:tx ~delay:period Low;        (* start *)
         shift ~pin:tx ~delay:period ();        (* data  *)
         brnz ~counter:0 ~target:3;
         set ~pin:tx ~delay:period High |]      (* stop  *)

let rec gcd a b = if b = 0 then a else gcd b (a mod b)

(* physical transitions only (level changes), not per-instruction events *)
let transition_times events ~pin =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = pin) events in
  let acc = ref [] and prev = ref Emu.L1 in
  List.iter
    (fun (e : Emu.event) ->
       if Emu.is_high e.v <> Emu.is_high !prev then acc := e.t :: !acc;
       prev := e.v)
    evs;
  List.rev !acc

let infer_period events ~pin =
  match transition_times events ~pin with
  | [] | [ _ ] -> None
  | t0 :: rest ->
    let _, intervals =
      List.fold_left (fun (prev, acc) t -> (t, (t - prev) :: acc)) (t0, []) rest
    in
    Some (List.fold_left gcd 0 intervals)

let decode_uart events ~period =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = tx) events in
  let rec first_fall prev = function
    | [] -> None
    | (e : Emu.event) :: tl ->
      if Emu.is_high prev && not (Emu.is_high e.v) then Some e.t else first_fall e.v tl
  in
  match first_fall Emu.L1 evs with
  | None -> None
  | Some t0 ->
    let b = ref 0 in
    for k = 0 to 7 do
      let ts = t0 + period * (k + 1) + period / 2 in
      if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:tx ~t:ts) then b := !b lor (1 lsl k)
    done;
    Some !b

let () =
  Printf.printf "=== inverse: observe an unknown UART, infer baud, decode ===\n";
  List.iter
    (fun (period, byte) ->
       let events = (Emu.run (uart_prog ~period byte)).events in
       (match infer_period events ~pin:tx with
        | Some pr ->
          check (Printf.sprintf "inferred bit period %d (true %d)" pr period) (pr = period);
          (match decode_uart events ~period:pr with
           | Some b ->
             check (Printf.sprintf "decoded 0x%02X with inferred period (true 0x%02X)" b byte) (b = byte)
           | None -> check "decode after inference" false)
        | None -> check "period inference" false))
    [ (373, 0xB4); (211, 0x3C); (434, 0x55) ];
  if !fails = 0 then Printf.printf "infer: baud recovered and payload decoded from the raw waveform.\n"
  else (Printf.eprintf "infer: %d FAILED\n" !fails; exit 1)
