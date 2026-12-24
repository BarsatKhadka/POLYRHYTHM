(* gen.ml -- 10BASE-T Manchester TRANSMIT at the TRUE 50 ns half-bit on the real
   SoC RTL. This is the TX half of the 10BASE-T line-timing claim, decoupled from
   the single-armed RX capture unit (see ../eth_10baset_rtl for the RX side and the
   honest capture-rate limit). Here the chip EMITS a 10BASE-T frame fragment --
   preamble (0x55) + SFD (0xD5) + payload byte -- Manchester-encoded on uo_out[0]
   as pure timed SETs on the HT-tick half-bit grid (NO TSTAMP/WAITPIN), so the
   appointment queue fires each half-bit edge on its exact key. At 60 MHz (16.67 ns
   tick) HT=3 => 50 ns half-bit = the real 10BASE-T Manchester half-bit (10 Mbit/s).

   The testbench measures the EMITTED edge times directly on the pin (an
   oscilloscope on uo_out[0]) and (a) checks the half-bit period == HT ticks and
   (b) clock-recovers + Manchester-decodes the line back to the sent frame. CRC32
   and the full 60-byte min-frame are ARITHMETIC => host-side (the chip is the
   timing engine); this TX proves the on-chip Manchester LINE TIMING at 10BASE-T
   rate. Convention: bit 0 = hi,lo half-bits; bit 1 = lo,hi; bytes LSB-first. *)

open Isa

let drv = 0     (* uo_out[0] : emitted 10BASE-T line *)

(* half-bit levels for a list of bytes, each LSB-first, Manchester-encoded *)
let halfbits_of_bytes bytes =
  List.concat_map
    (fun byte ->
       List.concat
         (List.init 8 (fun i ->
              let b = (byte lsr i) land 1 in
              if b = 1 then [0; 1] else [1; 0])))   (* 1->lo,hi ; 0->hi,lo *)
    bytes

let build frame_bytes ht =
  let hb = Array.of_list (halfbits_of_bytes frame_bytes) in
  let idle = 1 - hb.(0) in
  let prog = ref [] in
  let add i = prog := i :: !prog in
  add (set ~delay:ht ~pin:drv (if idle = 1 then High else Low));  (* idle lead *)
  Array.iter
    (fun lvl -> add (set ~delay:ht ~pin:drv (if lvl = 1 then High else Low)))
    hb;
  let setc_idx = List.length !prog in
  add (setc ~counter:0 1);
  add (brnz ~counter:0 ~target:setc_idx);
  (idle, Array.length hb, Array.of_list (List.rev !prog))

let () =
  let dir = if Array.length Sys.argv > 1 then Sys.argv.(1) else "." in
  let ht  = if Array.length Sys.argv > 2 then int_of_string Sys.argv.(2) else 3 in
  let manifest = open_out (Filename.concat dir "manifest.txt") in
  Printf.printf "=== 10BASE-T Manchester TRANSMIT at the true 50 ns half-bit (HT=%d ticks) ===\n" ht;
  Printf.printf "   at 60 MHz (16.67 ns tick) HT=%d => %d ns half-bit = 10BASE-T (100 ns bit, 10 Mbit/s).\n\n"
    ht (ht * 1667 / 100);
  (* frame fragment: 1 preamble byte + SFD + payload byte. 24 bits -> 48 half-bits
     -> ~50 prog words <= 64. Honest reduced preamble (real = 7x0x55); the capability
     is the LINE TIMING, the length is a memory-depth limit. *)
  let payloads = [ 0x4A; 0x00; 0xFF; 0xC3 ] in
  List.iter
    (fun payload ->
       let frame = [ 0x55; 0xD5; payload ] in
       let idle, nhb, prog = build frame ht in
       let nwords = Array.length prog in
       let name = Printf.sprintf "eth10tx_%02x" payload in
       let oc = open_out (Filename.concat dir (name ^ ".hex")) in
       Array.iter (fun i -> Printf.fprintf oc "%08x\n" (Isa.encode i)) prog;
       close_out oc;
       (* expected frame as a 24-bit integer, bit k = frame bit k (LSB-first per byte,
          preamble byte first). The TB rebuilds the same ordering from the line. *)
       Printf.printf "  %-14s frame=[55 D5 %02X] half-bits=%d words=%d idle=%d\n"
         name payload nhb nwords idle;
       (* manifest: name nwords nhb idle p0 p1 p2 (the three frame bytes) *)
       Printf.fprintf manifest "%s %d %d %d %d %d %d\n" name nwords nhb idle 0x55 0xD5 payload)
    payloads;
  close_out manifest;
  Printf.printf "\ngen: TX firmwares built. The TB measures emitted edge times on uo_out[0] (half-bit period)\n";
  Printf.printf "     and clock-recovers the frame back; recovered frame == sent proves the on-chip line timing.\n"
