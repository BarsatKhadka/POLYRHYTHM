(* gen.ml -- ADDITIVE IR-NEC frame emitter on the REAL SoC RTL.

   TASK 2 cross-check: the chip emits a full NEC infrared remote frame (the
   DEMODULATED envelope, active-low) on uo_out[0], and sigrok's `ir_nec` decoder
   recovers the address + command. NEC is pure pulse-distance timing, which is
   exactly what the appointment sequencer does -- so this is emitted from the RTL,
   not the model.

   NEC frame (active-low: idle HIGH, pulse LOW), standard 20 ns/tick @ 50 MHz:
     leader  : 9    ms LOW  + 4.5    ms HIGH   (= 13.5 ms AGC burst + long space)
     32 bits : 562.5 us LOW + {562.5 us (0) | 1687.5 us (1)} HIGH, LSB-first
               order = addr, ~addr, cmd, ~cmd
     trailer : 562.5 us LOW pulse, then idle HIGH
   sigrok ir_nec thresholds: lc=13.5ms, bit0=1.125ms, bit1=2.25ms (+/-5%), so the
   emitted durations are the real NEC durations (no compression / rescale).

   Durations exceed the 16-bit SET delay field (max 65535 ticks = 1.31 ms), so a
   `hold` chains several same-level SETs; iverilog dumps only the one real edge.
   The ~120-word frame needs the 512-word SRAM prog_mem (not the 64-word flop).

   dune exec ./test/sigrok_ext/nec_fw/gen.exe -- <outdir>   (default: .) *)

open Isa

let ir_pin = 0        (* uo_out[0] -> VCD channel LINE0 (the IR envelope) *)

(* tick budget per duration (1 tick = 20 ns): *)
let t_9ms     = 450_000   (* 9     ms *)
let t_4_5ms   = 225_000   (* 4.5   ms *)
let t_pulse   = 28_125    (* 562.5 us *)
let t_space0  = 28_125    (* 562.5 us (logical 0) *)
let t_space1  = 84_375    (* 1687.5 us (logical 1) *)
let t_idle    = 100_000   (* 2 ms lead/trail idle *)

let max_delay = 65_535

(* emit [level] held for [ticks], splitting into <=65535-tick SETs. Only the first
   SET changes the pin (an edge); the rest re-assert the same level (no new edge). *)
let hold prog level ticks =
  let remaining = ref ticks in
  while !remaining > 0 do
    let d = if !remaining > max_delay then max_delay else !remaining in
    prog := set ~delay:d ~pin:ir_pin level :: !prog;
    remaining := !remaining - d
  done

let bits_lsb_first byte = List.init 8 (fun i -> (byte lsr i) land 1)

let build ~addr ~cmd =
  let prog = ref [] in
  (* idle high lead *)
  hold prog High t_idle;
  (* leader: 9 ms pulse + 4.5 ms space *)
  hold prog Low  t_9ms;
  hold prog High t_4_5ms;
  (* 32 data bits: addr, ~addr, cmd, ~cmd ; each LSB-first *)
  let stream =
    bits_lsb_first addr @ bits_lsb_first ((lnot addr) land 0xFF)
    @ bits_lsb_first cmd @ bits_lsb_first ((lnot cmd) land 0xFF)
  in
  List.iter
    (fun b ->
       hold prog Low  t_pulse;
       hold prog High (if b = 1 then t_space1 else t_space0))
    stream;
  (* trailer pulse + return to idle high *)
  hold prog Low  t_pulse;
  hold prog High t_idle;
  (* park: spin so the pc does not run off the end of program memory *)
  let setc_idx = List.length !prog in
  prog := setc ~counter:0 1 :: !prog;
  prog := brnz ~counter:0 ~target:setc_idx :: !prog;
  Array.of_list (List.rev !prog)

let () =
  let dir = if Array.length Sys.argv > 1 then Sys.argv.(1) else "." in
  (try Unix.mkdir dir 0o755 with _ -> ());
  let addr = 0x04 and cmd = 0x08 in
  let prog = build ~addr ~cmd in
  let nwords = Array.length prog in
  (* model sanity: run on the emulator and confirm it produced the expected number
     of LOW->HIGH->... edges (33 pulses: leader + 32 bits + trailer). *)
  let evs = (Emu.run ~max_steps:1_000_000 prog).Emu.events in
  let edges =
    List.fold_left
      (fun (acc, prev) e ->
         if e.Emu.pin = ir_pin then
           (match prev with Some p when p = e.Emu.v -> (acc, prev)
                          | _ -> (acc + 1, Some e.Emu.v))
         else (acc, prev))
      (0, None) evs
    |> fst
  in
  let hexpath = Filename.concat dir "nec_frame.hex" in
  let oc = open_out hexpath in
  Array.iter (fun i -> Printf.fprintf oc "%08x\n" (Isa.encode i)) prog;
  close_out oc;
  Printf.printf "=== IR-NEC frame emitter (real NEC timing on the RTL) ===\n";
  Printf.printf "  addr=0x%02X cmd=0x%02X  words=%d  model edges(pin0)=%d\n"
    addr cmd nwords edges;
  Printf.printf "  wrote %s   (load on the SRAM prog_mem variant, NWORDS=%d)\n" hexpath nwords;
  (* also emit the expected total frame length in ticks (for RUNCYC sizing) *)
  let total =
    t_idle + t_9ms + t_4_5ms + t_pulse + t_idle
    + List.fold_left (fun a b -> a + t_pulse + (if b = 1 then t_space1 else t_space0)) 0
        (bits_lsb_first addr @ bits_lsb_first ((lnot addr) land 0xFF)
         @ bits_lsb_first cmd @ bits_lsb_first ((lnot cmd) land 0xFF))
  in
  Printf.printf "  frame length ~= %d ticks (~%.1f ms); use RUNCYC >= %d\n"
    total (float_of_int total *. 20.0 /. 1_000_000.0) (total + 20000)
