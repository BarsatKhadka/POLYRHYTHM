(* gen_captures.ml -- H7: emit a logic-analyzer capture (VCD) per protocol, openable
   by judges in PulseView (File > Import > VCD) or GTKWave with no extra tooling. Each
   capture is produced by running the real firmware on the emulator and dumping the pin
   waveform via Emu.write_vcd -- the same waveform the decoders/oracles verify.
     dune exec ./tools/captures/gen_captures.exe -- <outdir>   (default: docs/captures) *)
open Isa

(* a few representative protocol emitters (generated from the one ISA) *)
let uart ~pin byte =                         (* 8N1, LSB-first, period 20 *)
  let b k = if (byte lsr k) land 1 = 1 then High else Low in
  Array.of_list
    ([ set ~pin ~delay:20 Low ] @ List.init 8 (fun k -> set ~pin ~delay:20 (b k))
     @ [ set ~pin ~delay:20 High ])

let spi ~sck ~mosi byte =                    (* mode-0, MSB-first, 8 bits *)
  Array.of_list
    (List.concat (List.init 8 (fun i ->
         let bit = if (byte lsr (7 - i)) land 1 = 1 then High else Low in
         [ set ~pin:mosi ~delay:0 bit; set ~pin:sck ~delay:10 High; set ~pin:sck ~delay:10 Low ])))

let ws2812 ~pin bits =                        (* pulse-width: '1'=long high, '0'=short high *)
  Array.of_list
    (List.concat (List.map (fun bt ->
         if bt = 1 then [ set ~pin ~delay:8 High; set ~pin ~delay:4 Low ]
         else            [ set ~pin ~delay:4 High; set ~pin ~delay:8 Low ]) bits))

let servo ~pin us =                           (* 1.5 ms-ish pulse then idle (scaled ticks) *)
  [| set ~pin ~delay:us High; set ~pin ~delay:200 Low |]

let captures = [
  "uart_0x53",   uart ~pin:0 0x53,                    [0],      ["TX"];
  "spi_0xA5",    spi ~sck:0 ~mosi:1 0xA5,             [0;1],    ["SCK";"MOSI"];
  "ws2812_bits", ws2812 ~pin:0 [1;0;1;1;0;0;1;0],     [0],      ["DIN"];
  "servo_90deg", servo ~pin:0 75,                     [0],      ["PWM"];
]

let () =
  let outdir = if Array.length Sys.argv > 1 then Sys.argv.(1) else "docs/captures" in
  (try Unix.mkdir outdir 0o755 with _ -> ());
  List.iter (fun (name, prog, pins, names) ->
      let r = Emu.run prog in
      let path = Filename.concat outdir (name ^ ".vcd") in
      Emu.write_vcd path ~pins ~names r.Emu.events;
      Printf.printf "  wrote %s (%d edges)\n" path (List.length r.Emu.events))
    captures;
  Printf.printf "captures: %d VCDs written to %s -- open in PulseView (Import VCD) or GTKWave.\n"
    (List.length captures) outdir
