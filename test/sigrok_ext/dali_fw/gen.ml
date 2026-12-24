(* gen.ml -- ADDITIVE DALI forward-frame emitter on the REAL SoC RTL.

   Bonus TASK-2 cross-check: the chip emits a bi-phase (Manchester) DALI forward
   frame on uo_out[0]; sigrok's self-contained `dali` decoder (single logic line)
   recovers the address + command bytes. DALI is Manchester line coding at
   1200 bit/s (1 TE = half-bit = 416.67 us); again pure appointment timing.

   Frame (IEC 62386 forward frame, 17 bits = 1 start + 8 addr + 8 data, MSB-first):
     each bit is two half-bit (TE) windows. The sigrok `dali` PD records the bit as
     the SECOND-half level, so we encode  bit=1 -> [low, high], bit=0 -> [high, low]
     (idle HIGH for the default active-low polarity). The frame ends with the line
     held HIGH for >= 2 TE (the decoder's stop condition: two high half-bits).

   dune exec ./test/sigrok_ext/dali_fw/gen.exe -- <outdir>   (default: .) *)

open Isa

let dali_pin = 0            (* uo_out[0] -> VCD channel LINE0 *)
let te = 20_833            (* 416.67 us @ 20 ns/tick (1200 bit/s half-bit) *)

let addr = 0x5A and cmd = 0xA5

(* a Manchester symbol: bit=1 -> low then high; bit=0 -> high then low *)
let symbol prog b =
  if b = 1 then begin
    prog := set ~delay:te ~pin:dali_pin Low  :: !prog;
    prog := set ~delay:te ~pin:dali_pin High :: !prog
  end else begin
    prog := set ~delay:te ~pin:dali_pin High :: !prog;
    prog := set ~delay:te ~pin:dali_pin Low  :: !prog
  end

let bits_msb_first byte = List.init 8 (fun i -> (byte lsr (7 - i)) land 1)

let () =
  let dir = if Array.length Sys.argv > 1 then Sys.argv.(1) else "." in
  (try Unix.mkdir dir 0o755 with _ -> ());
  let prog = ref [] in
  (* idle HIGH lead *)
  prog := set ~delay:(4 * te) ~pin:dali_pin High :: !prog;
  (* start bit (always 1) + addr + cmd, MSB-first *)
  symbol prog 1;
  List.iter (symbol prog) (bits_msb_first addr);
  List.iter (symbol prog) (bits_msb_first cmd);
  (* stop: hold HIGH >= 2 TE, then park *)
  prog := set ~delay:(6 * te) ~pin:dali_pin High :: !prog;
  let setc_idx = List.length !prog in
  prog := setc ~counter:0 1 :: !prog;
  prog := brnz ~counter:0 ~target:setc_idx :: !prog;
  let arr = Array.of_list (List.rev !prog) in
  let nwords = Array.length arr in
  let hexpath = Filename.concat dir "dali_frame.hex" in
  let oc = open_out hexpath in
  Array.iter (fun i -> Printf.fprintf oc "%08x\n" (Isa.encode i)) arr;
  close_out oc;
  let total = (4 + 6) * te + 17 * 2 * te in
  Printf.printf "=== DALI forward-frame emitter (Manchester, real 1200 bit/s timing) ===\n";
  Printf.printf "  addr=0x%02X cmd=0x%02X  words=%d  frame ~= %d ticks (~%.1f ms); RUNCYC >= %d\n"
    addr cmd nwords total (float_of_int total *. 20.0 /. 1_000_000.0) (total + 5000);
  Printf.printf "  wrote %s\n" hexpath
