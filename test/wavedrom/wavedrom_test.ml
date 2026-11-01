(* wavedrom_test.ml -- B7: "held-out protocols implemented by drawing the
   diagram, no hand-written assembly". Each protocol below is a WaveDrom timing
   diagram (named lanes, per-unit wave strings). We compile each to PE-Chip
   emitter firmware with [Wavedrom.wave_to_firmware], replay it on [Emu.run],
   and assert the emulated waveform equals the drawn waveform at every time unit
   ([level_at] per unit == drawn level). A diagram passes iff it round-trips
   sample-for-sample AND compiled with zero hand-written instructions.

   Scope (be honest): this is the EMITTER side of B7 -- diagram -> emitter
   firmware that reproduces the drawn waveform. The RECOGNIZER side (diagram ->
   recognizer firmware that matches an incoming waveform) is follow-on. *)

open Wavedrom

let fails = ref 0
let total = ref 0

let check name c =
  incr total;
  Printf.printf "  [%s] %s\n" (if c then "PASS" else "FAIL") name;
  if not c then incr fails

(* ---- the four hand-DRAWN protocol diagrams (no assembly anywhere) ---- *)

(* 1. SPI mode-0 nibble 0xA (MSB-first 1,0,1,0): CS frames the burst, SCLK
      pulses low/high per bit, MOSI is set while SCLK is low and stable at the
      rising (sampling) edge, and the line is released (hi-Z) idle. Exercises 3
      lanes, HOLD, hi-Z, and many SIMULTANEOUS edges (SCLK falls while MOSI
      changes; the framing edges move CS+SCLK+MOSI together). *)
let spi =
  { unit = 10
  ; lanes =
      [ { name = "CS";   pin = 0; wave = "10.......1" }
      ; { name = "SCLK"; pin = 1; wave = "0010101010" }
      ; { name = "MOSI"; pin = 2; wave = "z1.0.1.0.z" }
      ]
  }

(* 2. UART 8N1 frame for 0x3A (idle high, start low, 8 data LSB-first, stop
      high). Single lane; exercises HOLD-run coalescing (the '1..' bit run and
      trailing idle). No simultaneous edges -> plain SET only. *)
let uart =
  { unit = 8
  ; lanes = [ { name = "TX"; pin = 0; wave = "100101..001." } ]
  }

(* 3. 1-Wire reset + presence on a single bidirectional line: master drives a
      long reset-low, RELEASES to hi-Z, the slave answers with a presence-low,
      then releases. Exercises hi-Z and HOLD on one lane. *)
let onewire =
  { unit = 12
  ; lanes = [ { name = "OWR"; pin = 0; wave = "10...z.0.z." } ]
  }

(* 4. I2C start + clocked bits + ack-release: SDA falls while SCL high (START),
      SCL clocks, SDA changes while SCL low, then SDA is RELEASED (hi-Z) for the
      ack while SCL rises -- a MIXED simultaneous edge (one pin driven, one
      released at the same cursor). Exercises 2 lanes, HOLD, hi-Z, simultaneous
      drive+release. *)
let i2c =
  { unit = 10
  ; lanes =
      [ { name = "SDA"; pin = 0; wave = "10.1.0.z" }
      ; { name = "SCL"; pin = 1; wave = "11010101" }
      ]
  }

let protocols =
  [ ("SPI mode-0 nibble 0xA", spi)
  ; ("UART 8N1 frame 0x3A", uart)
  ; ("1-Wire reset+presence", onewire)
  ; ("I2C start+bits+ack-release", i2c)
  ]

let () =
  Printf.printf
    "=== B7: WaveDrom diagram -> PE-Chip emitter firmware (no hand-written assembly) ===\n";
  let roundtrips = ref 0 and used_setm = ref 0 in
  List.iter
    (fun (name, d) ->
       let ok, prog, _events, miss = Wavedrom.verify d in
       let nsetm = Wavedrom.count_setm prog in
       if ok then incr roundtrips;
       if nsetm > 0 then incr used_setm;
       let detail =
         if ok then
           Printf.sprintf "%d instrs, %d SETM (simultaneous-edge) writes" (Array.length prog) nsetm
         else
           Printf.sprintf "mismatches at %s"
             (String.concat ", "
                (List.map (fun (lane, k) -> Printf.sprintf "%s@u%d" lane k) miss))
       in
       check (Printf.sprintf "%-28s round-trips [%s]" name detail) ok)
    protocols;
  Printf.printf
    "wavedrom: %d/%d diagrams compile + round-trip (drawn == emulated); %d used the A2 SETM atomic write for simultaneous edges.\n"
    !roundtrips (List.length protocols) !used_setm;
  if !fails = 0 then
    Printf.printf
      "B7 emitter side: PASS (%d protocols drawn as WaveDrom, zero hand-written assembly). Recognizer side is follow-on.\n"
      !total
  else begin
    Printf.eprintf "wavedrom: %d/%d FAILED\n" !fails !total;
    exit 1
  end
