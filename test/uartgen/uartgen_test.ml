(* diagnose test/test.py's uart_prog: run its exact words through the golden emulator
   and decode with a correct LSB-first 8N1 receiver, over ALL 256 bytes. *)
let bit = 434
let uart_prog byte =
  [| byte land 0xFF; 0x30000007; 0x100001B2; 0x200001B2; 0x40000003; 0x100101B2 |]
  |> Array.map Isa.decode
let decode_byte events =
  (* start bit low begins at t=0; data bit k center = (k+1)*bit + bit/2 *)
  let v = ref 0 in
  for k = 0 to 7 do
    let t = (k+1)*bit + bit/2 in
    if Emu.is_high (Emu.level_at events ~idle:L1 ~pin:0 ~t) then v := !v lor (1 lsl k)
  done; !v
let () =
  let bad = ref [] in
  for b = 0 to 255 do
    let r = Emu.run (uart_prog b) in
    let got = decode_byte r.Emu.events in
    if got <> b then bad := (b,got) :: !bad
  done;
  (match !bad with
   | [] -> Printf.printf "uartgen: uart_prog is CORRECT for all 256 bytes (LSB-first 8N1).\n"
   | l -> Printf.printf "uartgen: uart_prog MANGLES %d/256 bytes. examples: %s\n"
            (List.length l)
            (String.concat " " (List.map (fun (b,g)->Printf.sprintf "0x%02X->0x%02X" b g) (List.filteri (fun i _ -> i<6) l)));
          exit 1)
