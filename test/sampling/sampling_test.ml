(* sampling_test.ml -- the scheduled-sample OFFSET (critique #3).

   Sampling MISO at the *same* instant as the SCK launch is wrong: the external
   device presents valid data only t_valid after the edge, and our input path adds
   a synchroniser latency. So three distinct times must be separated:
     - clock launch    : tr   (the SCK edge the engine drives)
     - device valid     : tr + t_valid
     - sample instant   : tr + offset   (offset must cover t_valid + sync latency)
   We drive the clock from the engine, model a device + a 2-FF synchroniser, and
   show the decoded byte is wrong for offset < t_valid and correct once offset
   covers (t_valid + sync). This is why the appointment's sample action carries an
   offset, not "same instant". *)

open Isa

let fails = ref 0
let check name cond =
  Printf.printf "  [%s] %s\n" (if cond then "PASS" else "FAIL") name;
  if not cond then incr fails

let sck = 1
let period = 20
let t_valid = 5      (* device presents data 5 cycles after the clock edge *)
let sync_latency = 2 (* 2-FF input synchroniser *)

(* engine-driven SCK: 8 rising edges *)
let clock_prog =
  [| setc ~counter:0 7;
     set ~pin:sck ~delay:period High;   (* 1: loop -- rising *)
     set ~pin:sck ~delay:period Low;    (* 2: falling *)
     brnz ~counter:0 ~target:1 |]

let rising events ~pin ~idle =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = pin) events in
  let acc = ref [] and prev = ref idle in
  List.iter (fun (e : Emu.event) ->
      if (not (Emu.is_high !prev)) && Emu.is_high e.v then acc := e.t :: !acc;
      prev := e.v) evs;
  Array.of_list (List.rev !acc)

let () =
  Printf.printf "=== scheduled-sample offset (launch vs valid vs sample) ===\n";
  let edges = rising (Emu.run clock_prog).Emu.events ~pin:sck ~idle:Emu.L0 in
  let byte = 0xB4 in
  let bit_msb k = (byte lsr (7 - k)) land 1 in
  (* device: bit k becomes valid at edges.(k)+t_valid and holds until the next *)
  let device_bit_at ts =
    (* index of the latest edge whose data is already valid by [ts] *)
    let j = ref (-1) in
    Array.iteri (fun k tr -> if tr + t_valid <= ts then j := k) edges;
    if !j < 0 then 0 else bit_msb !j
  in
  (* sample MISO at launch + offset, through the synchroniser (adds latency) *)
  let decode_at_offset offset =
    let b = ref 0 in
    Array.iter (fun tr ->
        let sample_time = tr + offset - sync_latency in  (* effective capture *)
        b := (!b lsl 1) lor device_bit_at sample_time)
      edges;
    !b
  in
  List.iter (fun offset ->
      let got = decode_at_offset offset in
      let correct = got = byte in
      let should = offset >= t_valid + sync_latency && offset < period in
      check (Printf.sprintf "offset=%2d -> 0x%02X %s" offset got
               (if correct then "(correct)" else "(wrong)"))
        (correct = should))
    [ 0; 3; 7; 10; 15 ];
  Printf.printf "  (t_valid=%d, sync=%d => offset must be >= %d)\n" t_valid sync_latency (t_valid + sync_latency);
  if !fails = 0 then
    Printf.printf "sampling: launch/valid/sample times are distinct; offset must cover t_valid+sync. Verified.\n"
  else (Printf.eprintf "sampling: %d FAILED\n" !fails; exit 1)
