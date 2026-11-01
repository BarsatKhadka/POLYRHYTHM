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

(* ===================== B7 recognizer-side round-trip =====================

   emit o recognize: for a CLOCKED protocol drawn as a diagram we (1) compile
   the EMITTER firmware and run it to produce the waveform, (2) feed that very
   waveform back as the input stimulus to the RECOGNIZER firmware compiled from
   the SAME diagram, and (3) assert the recognizer recovers the drawn data --
   the data-lane value sampled at each active clock edge. No hand-written
   assembly on either side. *)

(* turn an emitter event stream into an [Emu.run] input stimulus: pin [p] is
   high at time [t] iff the reconstructed level there is high (Lz counts high,
   matching Emu.is_high). *)
let input_of_events events ~idle p t =
  Emu.is_high (Emu.level_at events ~idle ~pin:p ~t)

(* the drawn data: the data lane's resolved value at each active clock edge. *)
let drawn_bits (d : Wavedrom.diagram) ~clock ~data ~(active : Isa.edge) =
  let clk = List.find (fun (l : Wavedrom.lane) -> l.name = clock) d.lanes in
  let dat = List.find (fun (l : Wavedrom.lane) -> l.name = data) d.lanes in
  let drive, _ = Wavedrom.resolve dat.wave in
  let rising = active = Isa.Rising in
  List.map
    (fun k -> if Wavedrom.sym_is_high drive.(k) then 1 else 0)
    (Wavedrom.edge_units ~rising clk.wave)

(* recovered data: the SAMPLE captures (tag 1), one per clock edge, projected to
   the single data pin's bit. *)
let recovered_bits (d : Wavedrom.diagram) ~data captures =
  let dat = List.find (fun (l : Wavedrom.lane) -> l.name = data) d.lanes in
  captures
  |> List.filter (fun (tag, _) -> tag = 1)
  |> List.map (fun (_, v) -> (v lsr dat.pin) land 1)

let bits_to_string bs = String.concat "" (List.map string_of_int bs)

(* run the full emit o recognize round-trip for one clocked protocol. *)
let recognizer_roundtrip ?(active = Isa.Rising) name (d : Wavedrom.diagram)
    ~clock ~data ~idle =
  (* 1. emitter firmware -> waveform *)
  let emit_prog = Wavedrom.wave_to_firmware d in
  let events = (Emu.run emit_prog).Emu.events in
  (* 2. recognizer firmware, run on the emitter's own waveform *)
  let rec_prog = Wavedrom.wave_to_recognizer ~clock ~data:[ data ] ~active d in
  let input = input_of_events events ~idle in
  let captures = (Emu.run ~input rec_prog).Emu.captures in
  (* 3. compare drawn vs recovered *)
  let want = drawn_bits d ~clock ~data ~active in
  let got = recovered_bits d ~data captures in
  let ok = want = got in
  check
    (Printf.sprintf "%-26s emit->recognize: drawn %s == recovered %s (%d edges, %d recognizer instrs)"
       name (bits_to_string want) (bits_to_string got) (List.length want)
       (Array.length rec_prog))
    ok;
  ok

(* a second clocked protocol drawn fresh: an 8-bit MSB-first clocked serial
   (Microwire-style) shifting 0xB4 = 1011_0100 -- data stable at each rising
   SCK edge, changing only while SCK is low. Distinct from SPI's 4-bit nibble. *)
let microwire =
  { Wavedrom.unit = 6
  ; lanes =
      [ { name = "SCK"; pin = 1; wave = "0101010101010101" }
      ; { name = "SI";  pin = 2; wave = "1.0.1.1.0.1.0.0." }
      ]
  }

(* a self-timed lane for the TSTAMP path: a pulse train on one bidirectional
   line (1-Wire-ish), recognized by timestamping its edges. *)
let selftimed =
  { Wavedrom.unit = 7
  ; lanes = [ { name = "OWR"; pin = 3; wave = "010110" } ]
  }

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

  (* ---- recognizer side: emit o recognize round-trip for CLOCKED protocols ---- *)
  Printf.printf
    "\n=== B7 recognizer: diagram -> recognizer firmware, run on the emitter's own waveform ===\n";
  let rec_ok = ref 0 and rec_total = ref 0 in
  let do_rec ?(active = Isa.Rising) name d ~clock ~data ~idle =
    incr rec_total;
    if recognizer_roundtrip ~active name d ~clock ~data ~idle then incr rec_ok
  in
  (* SPI (existing diagram): SCLK clock, MOSI data, sampled at the rising edge.
     MOSI idles hi-Z but is DRIVEN 1/0/1/0 at every sampled edge. *)
  do_rec "SPI mode-0 (SCLK/MOSI)" spi ~clock:"SCLK" ~data:"MOSI" ~idle:Emu.L0;
  (* Microwire-style 8-bit clocked serial drawn fresh: SCK clock, SI data. *)
  do_rec "Microwire 8-bit (SCK/SI)" microwire ~clock:"SCK" ~data:"SI" ~idle:Emu.L0;
  Printf.printf
    "wavedrom recognizer: %d/%d CLOCKED protocols round-trip emit->recognize (drawn data == recovered via WAITPIN+SAMPLE, no hand-written assembly).\n"
    !rec_ok !rec_total;

  (* ---- self-timed TSTAMP path: recover edge TIMES of a self-timed lane ---- *)
  let emit_prog = Wavedrom.wave_to_firmware selftimed in
  let st_events = (Emu.run emit_prog).Emu.events in
  let st_input = input_of_events st_events ~idle:Emu.L0 in
  let st_rec = Wavedrom.wave_to_recognizer selftimed in  (* no clock -> self-timed *)
  let st_caps = (Emu.run ~input:st_input st_rec).Emu.captures in
  let st_lane = List.hd selftimed.Wavedrom.lanes in
  let want_times =
    List.map (fun (k, _rising) -> k * selftimed.Wavedrom.unit)
      (Wavedrom.edges_in_order st_lane.Wavedrom.wave)
  in
  let got_times =
    st_caps |> List.filter (fun (tag, _) -> tag = 2) |> List.map snd
  in
  check
    (Printf.sprintf
       "self-timed OWR TSTAMP: drawn edge-times [%s] == recovered [%s] (%d edges)"
       (String.concat ";" (List.map string_of_int want_times))
       (String.concat ";" (List.map string_of_int got_times))
       (List.length want_times))
    (want_times = got_times);

  if !fails = 0 then begin
    Printf.printf
      "\nB7: PASS. Emitter: %d protocols drawn as WaveDrom. Recognizer: %d/%d CLOCKED protocols round-trip emit->recognize via compiled WAITPIN+SAMPLE; self-timed lanes recovered via compiled TSTAMP. Zero hand-written assembly.\n"
      (List.length protocols) !rec_ok !rec_total;
    Printf.printf
      "Honest scope: the recognizer compiler handles (a) CLOCKED lanes (named clock -> WAITPIN edge + SAMPLE data, recovers bits) and (b) SELF-TIMED single lanes (TSTAMP each edge, recovers edge times). NOT yet handled: multi-lane self-timed interleaving, and clock-recovery for embedded-clock codes (e.g. Manchester).\n"
  end
  else begin
    Printf.eprintf "wavedrom: %d/%d FAILED\n" !fails !total;
    exit 1
  end
