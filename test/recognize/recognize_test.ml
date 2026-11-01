(* recognize_test.ml -- PE-Chip is BIDIRECTIONAL: the same frozen ISA that EMITS
   a protocol can also RECOGNIZE one. Output-only timed-I/O engines (ARTIQ RTIO,
   XMOS timed ports, GPIOCP, Timing-Accurate GPIO) drive pins; they do not run a
   recognizer on the same datapath. Here a *recognizer firmware* -- built from the
   existing verbs only (WAITPIN to follow an external clock, BRPIN to sample the
   data line, SET to record) -- reads an externally clocked SPI byte and drives the
   recovered bits onto parallel output pins, where an independent oracle reads them.

   This demonstrates the recognition DIRECTION of the provably-inverse emit/recognize
   pair on the real ISA (no new verb), i.e. the chip listens, not just talks. It runs
   on the reference model (emulator) with a cycle-faithful SPI-master input stimulus;
   the RTL/chip port reuses the execsim input-driving path (future work, noted). *)

open Isa

let fails = ref 0
let check name c = Printf.printf "  [%s] %s\n" (if c then "PASS" else "FAIL") name; if not c then incr fails

let sck = 8 and mosi = 9           (* external master drives these inputs *)
let period = 100                   (* one SPI clock period in ticks *)

(* SPI-slave recognizer firmware, 8 bits MSB-first. Per bit k (program base k*4):
     base+0  WAITPIN sck High            -- wait for the clock rising edge
     base+1  BRPIN  mosi Low -> base+3   -- if data is LOW, skip (out pin stays 0)
     base+2  SET    out_k High           -- data HIGH: record a 1 on output pin k
     base+3  WAITPIN sck Low             -- wait for the clock falling edge
   out_k ends High iff data bit k was 1. No unconditional jump needed: the BRPIN
   on the complementary level skips the SET. *)
let recognizer () =
  Array.concat (List.init 8 (fun k ->
      let base = k * 4 in
      [| waitpin ~pin:sck ~level:1;
         brpin ~pin:mosi ~level:0 ~target:(base + 3);
         set ~pin:k ~delay:5 High;
         waitpin ~pin:sck ~level:0 |]))

(* SPI-master stimulus: clock is a square wave (high in the 2nd half of each
   period); mosi carries bit k (MSB-first) during period k. A function of time, so
   the emulator's WAITPIN (which advances `now` until the level matches) follows it. *)
let master byte pin t =
  if pin = sck then (t mod period) >= period / 2
  else if pin = mosi then (let k = t / period in k < 8 && ((byte lsr (7 - k)) land 1) = 1)
  else true

(* oracle: read the final level of each output pin, MSB-first *)
let recovered events =
  let b = ref 0 in
  for k = 0 to 7 do
    if Emu.is_high (Emu.level_at events ~idle:Emu.L0 ~pin:k ~t:1_000_000)
    then b := !b lor (1 lsl (7 - k))
  done; !b

let roundtrip byte =
  let events = (Emu.run ~input:(master byte) (recognizer ())).Emu.events in
  recovered events

let () =
  Printf.printf "=== bidirectional: the frozen ISA RECOGNIZES an externally clocked SPI byte ===\n";
  List.iter (fun byte ->
      let got = roundtrip byte in
      check (Printf.sprintf "recognizer: SPI byte 0x%02X -> recovered 0x%02X" byte got) (got = byte))
    [ 0xB4; 0x55; 0xAA; 0x00; 0xFF; 0xA5; 0x3C; 0x01 ];
  if !fails = 0 then
    Printf.printf "recognize: the chip LISTENS -- the same ISA that emits a protocol recovers an incoming one, bits driven out for the host. Bidirectional on one datapath (the direction output-only engines lack).\n"
  else (Printf.eprintf "recognize: %d FAILED\n" !fails; exit 1)
