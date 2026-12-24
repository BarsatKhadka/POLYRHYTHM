(* gen.ml -- ADDITIVE "clean clocked" firmware generator.

   Goal: upgrade the clocked protocol families from "qualified" (RTL DATA line +
   a RECONSTRUCTED sample clock) to CLEAN (the REAL SoC emits BOTH a clock pin AND
   a data pin, and the third-party sigrok `spi` decoder uses the CHIP'S OWN clock
   -- no reconstruction).

   This re-uses the exact two-pin drive discipline already proven on the real RTL
   by test/usb_rtl/gen.ml (which drives uo_out[0]=D+ and uo_out[1]=D- at the same
   time cursor): a zero-delay SET on one pin chained with a delayed SET on another.
   The emulator (lib/emu) runs the identical appointment model as the RTL sequencer.

   Pin map (matches rtl/sigrok_ext_emit_tb.v LINE0/LINE1 dumps):
     uo_out[0] = DATA  (MOSI / TDI)         -> VCD channel LINE0
     uo_out[1] = CLK   (SCK / TCK)          -> VCD channel LINE1

   Per bit (SPI mode-0: CPOL=0 idle-low clock, CPHA=0 sample on rising edge):
     SET data = bit, delay = P/4   (set up the data P/4 ticks before the clock edge)
     SET clk  = High, delay = P/4  (rising edge: the sampling edge -- data already stable)
     SET clk  = Low,  delay = P/2  (falling edge; one full bit period = P ticks)
   Clock idles LOW before the first bit and ends LOW after the last.

   dune exec ./test/sigrok_ext/clean_fw/gen.exe -- <outdir>   (default: .) *)

open Isa

let data_pin = 0   (* uo_out[0] : DATA (MOSI/TDI)  -> LINE0 *)
let clk_pin  = 1   (* uo_out[1] : CLK  (SCK/TCK)   -> LINE1 *)

type bitorder = Msb_first | Lsb_first

type proto = {
  name : string;
  p : int;              (* bit period in ticks (1 tick = 1 clk = 20 ns @ 50 MHz) *)
  nbits : int;
  order : bitorder;
  semantics : string;
}

(* produce the data-bit sequence in EMISSION order for the given bit order. *)
let bit_sequence order nbits payload =
  List.init nbits (fun i ->
      let idx = match order with
        | Lsb_first -> i                 (* bit0 first *)
        | Msb_first -> nbits - 1 - i in  (* bit(nbits-1) first *)
      (payload lsr idx) land 1)

let build pr payload =
  let prog = ref [] in
  let add i = prog := i :: !prog in
  let q = pr.p / 4 and h = pr.p / 2 in
  (* idle: clock low, data low, hold one full period so the line settles *)
  add (set ~delay:0 ~pin:clk_pin  Low);
  add (set ~delay:pr.p ~pin:data_pin Low);
  List.iter
    (fun b ->
       let v = if b = 1 then High else Low in
       add (set ~delay:q ~pin:data_pin v);   (* set up data P/4 before edge *)
       add (set ~delay:q ~pin:clk_pin  High);(* rising edge -> sample point *)
       add (set ~delay:h ~pin:clk_pin  Low)) (* falling edge; P ticks/bit total *)
    (bit_sequence pr.order pr.nbits payload);
  (* make sure data/clock park LOW, then spin so the pc does not run off *)
  add (set ~delay:0 ~pin:clk_pin  Low);
  let setc_idx = List.length !prog in
  add (setc ~counter:0 1);
  add (brnz ~counter:0 ~target:setc_idx);
  Array.of_list (List.rev !prog)

(* model-level self-check: run on the emulator, sample DATA at each bit centre on
   the known clock grid, and confirm the recovered value equals the payload. This
   is the SAME appointment engine the RTL runs; the RTL VCD is decoded by sigrok. *)
let selfcheck pr payload prog =
  let evs = (Emu.run prog).Emu.events in
  (* first rising clock edge is at tick: idle(P) + P/4 (data setup). Bit centre k
     is at that edge + k*P; sample DATA there. *)
  let first_edge = pr.p + pr.p / 4 in
  let seq = bit_sequence pr.order pr.nbits payload in
  let rec_bits =
    List.mapi
      (fun k _ ->
         let t = first_edge + k * pr.p in
         if Emu.is_high (Emu.level_at evs ~idle:Emu.L0 ~pin:data_pin ~t) then 1 else 0)
      seq
  in
  rec_bits = seq

let byte_cases = [ 0x00; 0xFF; 0x55; 0xAA; 0xA5; 0xC3 ]
let word12_cases = [ 0x000; 0xFFF; 0x555; 0xAAA; 0xA5A; 0xC3C ]
let nib_cases = [ 0x0; 0x0F; 0x05; 0x0A; 0xA5; 0xC3 ]

let protos = [
  ({ name = "spi_mode0"; p = 20; nbits = 8; order = Msb_first;
     semantics = "SPI mode-0 (CPOL=0,CPHA=0) 8-bit MSB-first, chip clock on uo_out[1]" },
   byte_cases);
  ({ name = "clk_byte"; p = 24; nbits = 8; order = Msb_first;
     semantics = "synchronous clocked byte, 8-bit MSB-first, chip clock on uo_out[1]" },
   byte_cases);
  ({ name = "spi12"; p = 20; nbits = 12; order = Msb_first;
     semantics = "SPI 12-bit word, MSB-first, chip clock on uo_out[1]" },
   word12_cases);
  ({ name = "apa102"; p = 16; nbits = 8; order = Msb_first;
     semantics = "APA102/clocked LED byte, 8-bit MSB-first, chip clock on uo_out[1]" },
   byte_cases);
  ({ name = "clk_word12_lsb"; p = 20; nbits = 12; order = Lsb_first;
     semantics = "12-bit clocked word, LSB-first, chip clock on uo_out[1]" },
   word12_cases);
  ({ name = "nibble_bus"; p = 24; nbits = 8; order = Msb_first;
     semantics = "nibble-bus clocked byte, 8-bit MSB-first, chip clock on uo_out[1]" },
   nib_cases);
  ({ name = "jtag_tdi"; p = 28; nbits = 8; order = Lsb_first;
     semantics = "JTAG TDI shift w/ real TCK, 8-bit LSB-first, chip clock (TCK) on uo_out[1]" },
   byte_cases);
]

let suffix n = Printf.sprintf "_%x" n

let () =
  let dir = if Array.length Sys.argv > 1 then Sys.argv.(1) else "." in
  (try Unix.mkdir dir 0o755 with _ -> ());
  let manifest = open_out (Filename.concat dir "manifest.txt") in
  Printf.printf "=== clean clocked firmware generator (chip emits CLK + DATA on two pins) ===\n";
  let any_fail = ref false in
  List.iter
    (fun (pr, cases) ->
       List.iter
         (fun payload ->
            let prog = build pr payload in
            let nwords = Array.length prog in
            let ok = selfcheck pr payload prog in
            if not ok then any_fail := true;
            let name = pr.name ^ suffix payload in
            let hexpath = Filename.concat dir (name ^ ".hex") in
            let oc = open_out hexpath in
            Array.iter (fun i -> Printf.fprintf oc "%08x\n" (Isa.encode i)) prog;
            close_out oc;
            Printf.printf "  %-20s payload=0x%03X  words=%-3d P=%-3d %-9s  model-selfcheck:%s\n"
              name payload nwords pr.p
              (match pr.order with Msb_first -> "MSB" | Lsb_first -> "LSB")
              (if ok then " OK" else " MISMATCH");
            Printf.fprintf manifest "%s %d %d %d %d %s\n" name nwords pr.p pr.nbits payload
              (match pr.order with Msb_first -> "msb-first" | Lsb_first -> "lsb-first"))
         cases)
    protos;
  close_out manifest;
  if !any_fail then (Printf.eprintf "gen: model-level self-check FAILED\n"; exit 1)
  else Printf.printf "\ngen: all clean-clocked firmwares built + model-self-checked; hex+manifest -> %s\n" dir
