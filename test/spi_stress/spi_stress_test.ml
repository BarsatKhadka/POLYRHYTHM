(* spi_stress_test.ml -- checklist item C2 (SPI complete): a randomized stress
   suite at the EMULATOR level, in the same spirit as test/uart_stress (C1).

   SPI is generated from the one appointment-ISA as two independent pin
   waveforms: CLK on one pin, MOSI on another, built from set_cfg/load/shift/set.
   We sweep the WHOLE controller configuration space:

     - all four SPI modes 0..3.  Mode = CPOL*2 + CPHA, where
         CPOL = idle clock level (0 => idle low, 1 => idle high),
         CPHA = sampling phase (0 => sample on the LEADING clock edge and change
                data on the trailing edge; 1 => change data on the leading edge
                and sample on the TRAILING edge).
       The data bit is always presented so that it is stable at the sampling
       edge for that mode (CPHA=0: driven while the clock is idle, one half-period
       before the leading edge; CPHA=1: driven at the leading edge, sampled a
       half-period later at the trailing edge).
     - bit order MSB-first or LSB-first, via set_cfg cfg_shiftdir.
     - word length 8 / 16 / 24 / 32, via set_cfg cfg_shiftwidth.

   The appointment-ISA LOAD carries a 16-bit immediate (architecture.md S4: the
   operand field is 16 bits) while the shifter is 32-bit, so a word wider than 16
   bits is streamed as consecutive <=16-bit shift frames -- each frame LOADed and
   shifted with cfg_shiftwidth set to the frame size and cfg_shiftdir set to the
   bit order -- concatenated so the GLOBAL serial stream is exactly the full
   word MSB- or LSB-first.  cfg_shiftwidth therefore equals the word length for
   the 8/16 cases and the frame length (16/16 or 16/8) for 32/24.

   An INDEPENDENT receiver (written from the SPI spec, not the generator) picks
   the correct clock edge for the mode -- rising for modes {0,3}, falling for
   {1,2} -- samples MOSI at each such edge, and reassembles the word per the bit
   order and width.  Round-trip must hold for every (mode x order x width x word).

   Same discipline as test/breadth{,2,3}: only Isa builders, run on Emu.run, and
   a decoder that only looks at the resulting pin waveform. *)

open Isa

let fails = ref 0
let check name c = Printf.printf "  [%s] %s\n" (if c then "PASS" else "FAIL") name; if not c then incr fails
let run p = (Emu.run p).Emu.events
let xfers = ref 0   (* total word-transfers exercised *)

(* ---- pins / timing ---- *)
let clk = 0 and mosi = 1
let hp = 8          (* clock half-period (ticks) *)

(* ---- edge extraction (independent of the generator) ---- *)
let rising events ~pin ~idle =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = pin) events in
  let acc = ref [] and prev = ref idle in
  List.iter (fun (e : Emu.event) -> if (not (Emu.is_high !prev)) && Emu.is_high e.v then acc := e.t :: !acc; prev := e.v) evs;
  List.rev !acc
let falling events ~pin ~idle =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = pin) events in
  let acc = ref [] and prev = ref idle in
  List.iter (fun (e : Emu.event) -> if Emu.is_high !prev && (not (Emu.is_high e.v)) then acc := e.t :: !acc; prev := e.v) evs;
  List.rev !acc

(* ---- configuration helpers ---- *)
type order = Msb | Lsb
let order_name = function Msb -> "MSB" | Lsb -> "LSB"
let _ = order_name
let dir_of = function Msb -> 1 | Lsb -> 0

(* split a w-bit value into <=16-bit frames, in EMISSION order for [order].
   Each frame (fw, fv) is shifted with cfg_shiftwidth=fw and cfg_shiftdir=order,
   so concatenating the frames yields the full word's MSB/LSB-first stream. *)
let frames ~order ~w v =
  let rec sizes rem = if rem <= 16 then [ rem ] else 16 :: sizes (rem - 16) in
  match order with
  | Msb ->
    (* leading end is the MSB: first frame holds the highest bits *)
    let _, acc =
      List.fold_left (fun (hi, acc) fw ->
          let lo = hi - fw in
          (lo, (fw, (v lsr lo) land ((1 lsl fw) - 1)) :: acc))
        (w, []) (sizes w) in
    List.rev acc
  | Lsb ->
    (* leading end is the LSB: first frame holds the lowest bits *)
    let _, acc =
      List.fold_left (fun (lo, acc) fw ->
          (lo + fw, (fw, (v lsr lo) land ((1 lsl fw) - 1)) :: acc))
        (0, []) (sizes w) in
    List.rev acc

(* ---- GENERATOR: an SPI controller built from the one ISA ----
   For each bit, MOSI is driven (via [shift], which honours cfg_shiftdir/width)
   and the clock makes one leading+trailing transition.  The leading/trailing
   edge roles swap with CPHA so the sampling edge always lands on a stable bit. *)
let bit_cycle ~cpha ~idle ~active =
  if cpha = 0 then
    (* sample on LEADING edge: present the data a half-period early (clock idle),
       raise the clock (leading = sample), then lower it (trailing). *)
    [ shift ~pin:mosi ~delay:hp ()
    ; set ~pin:clk ~delay:hp active
    ; set ~pin:clk ~delay:hp idle ]
  else
    (* sample on TRAILING edge: change the data at the leading edge, then the
       trailing edge (a half-period later) samples a now-stable bit. *)
    [ shift ~pin:mosi ~delay:0 ()
    ; set ~pin:clk ~delay:hp active
    ; set ~pin:clk ~delay:hp idle ]

let spi_xfer ~mode ~order ~w words =
  let cpha = mode land 1 and cpol = mode / 2 in
  let idle   = if cpol = 1 then High else Low in
  let active = if cpol = 1 then Low  else High in
  let dir = dir_of order in
  let word_instrs v =
    List.concat_map (fun (fw, fv) ->
        set_cfg ~reg:Emu.cfg_shiftdir dir
        :: set_cfg ~reg:Emu.cfg_shiftwidth fw
        :: load fv
        :: List.concat (List.init fw (fun _ -> bit_cycle ~cpha ~idle ~active)))
      (frames ~order ~w v)
  in
  Array.of_list (
    set ~pin:clk ~delay:hp idle                 (* establish the idle clock level *)
    :: List.concat_map word_instrs words)

(* ---- INDEPENDENT RECEIVER (from the SPI spec) ---- *)
(* which clock edge the mode samples on, and the clock's idle level *)
let sample_edges events ~mode =
  let cpol = mode / 2 in
  let idle = if cpol = 1 then Emu.L1 else Emu.L0 in
  (* mode 0 (CPOL0/CPHA0) & mode 3 (CPOL1/CPHA1) sample on RISING;
     mode 1 (CPOL0/CPHA1) & mode 2 (CPOL1/CPHA0) sample on FALLING. *)
  if mode = 0 || mode = 3 then rising events ~pin:clk ~idle
  else falling events ~pin:clk ~idle

let reconstruct ~order ~w bits =
  ignore w;
  match order with
  | Msb -> List.fold_left (fun acc b -> (acc lsl 1) lor b) 0 bits
  | Lsb -> fst (List.fold_left (fun (acc, k) b -> (acc lor (b lsl k), k + 1)) (0, 0) bits)

(* decode [nwords] words of [w] bits from the waveform *)
let decode events ~mode ~order ~w ~nwords =
  let edges = Array.of_list (sample_edges events ~mode) in
  List.init nwords (fun wi ->
      let bits = List.init w (fun k ->
          let t = edges.(wi * w + k) in
          if Emu.is_high (Emu.level_at events ~idle:Emu.L0 ~pin:mosi ~t) then 1 else 0) in
      reconstruct ~order ~w bits)

let decode1 events ~mode ~order ~w = List.hd (decode events ~mode ~order ~w ~nwords:1)

(* ---- random w-bit word (Random.int tops out at 2^30, so build from bits) ---- *)
let rand_word w =
  let v = (Random.bits () lsl 30) lor Random.bits () in
  v land ((1 lsl w) - 1)

(* ---- runner ---- *)
let () =
  Random.init 0x5B1;
  Printf.printf "=== SPI stress suite (C2): CLK+MOSI from the one ISA, independent receiver ===\n";

  let modes = [ 0; 1; 2; 3 ] and orders = [ Msb; Lsb ] and widths = [ 8; 16; 24; 32 ] in

  (* 1. mode x order x width matrix: every combination, several random words *)
  let per_combo = 16 in
  let matrix_ok = ref true and combos = ref 0 in
  List.iter (fun mode ->
      List.iter (fun order ->
          List.iter (fun w ->
              incr combos;
              for _ = 1 to per_combo do
                let v = rand_word w in
                incr xfers;
                if decode1 (run (spi_xfer ~mode ~order ~w [ v ])) ~mode ~order ~w <> v
                then matrix_ok := false
              done)
            widths)
        orders)
    modes;
  check (Printf.sprintf "mode x order x width matrix: %d combos x %d words round-trip" !combos per_combo) !matrix_ok;

  (* 2. first/last-bit words explicitly: MSB set (0x80..), LSB set (..01), both,
     and all-ones -- the classic mode/phase bug sites. *)
  let edge_ok = ref true in
  List.iter (fun mode ->
      List.iter (fun order ->
          List.iter (fun w ->
              let only_msb = 1 lsl (w - 1) in
              let only_lsb = 1 in
              let both = only_msb lor only_lsb in
              let all_ones = (1 lsl w) - 1 in
              List.iter (fun v ->
                  incr xfers;
                  if decode1 (run (spi_xfer ~mode ~order ~w [ v ])) ~mode ~order ~w <> v
                  then edge_ok := false)
                [ only_msb; only_lsb; both; all_ones ])
            widths)
        orders)
    modes;
  check "first/last-bit words (0x80.., ..01, both, all-ones) round-trip in every mode/order/width" !edge_ok;

  (* 3. random fuzz: thousands of random (mode, order, width, word) *)
  let fuzz_n = 5000 in
  let fuzz_ok = ref 0 in
  for _ = 1 to fuzz_n do
    let mode = List.nth modes (Random.int 4) in
    let order = List.nth orders (Random.int 2) in
    let w = List.nth widths (Random.int 4) in
    let v = rand_word w in
    incr xfers;
    if decode1 (run (spi_xfer ~mode ~order ~w [ v ])) ~mode ~order ~w = v then incr fuzz_ok
  done;
  check (Printf.sprintf "random fuzz: %d/%d transfers round-trip" !fuzz_ok fuzz_n) (!fuzz_ok = fuzz_n);

  (* 4. transfer longer than the queue depth (16): 4 x 8-bit words = 32 MOSI
     appointments (+64 clock edges) in one transfer still decodes, in every mode. *)
  let long_ok = ref true in
  List.iter (fun mode ->
      List.iter (fun order ->
          let ws = [ 0xA5; 0x3C; 0x80; 0x01 ] in   (* 4 x 8-bit = 32 appointments > depth 16 *)
          xfers := !xfers + List.length ws;
          let got = decode (run (spi_xfer ~mode ~order ~w:8 ws)) ~mode ~order ~w:8 ~nwords:(List.length ws) in
          if got <> ws then long_ok := false)
        orders)
    modes;
  check "multi-word transfer (4 x 8-bit = 32 appointments > queue depth 16) decodes in every mode/order" !long_ok;

  Printf.printf "  total transfers exercised: %d across %d (mode x order x width) combos\n" !xfers !combos;
  if !fails = 0 then
    Printf.printf "spi_stress: C2 SPI complete -- %d transfers across all 4 modes x {MSB,LSB} x {8,16,24,32}-bit \
                   all round-trip from the one ISA + independent receiver; first/last-bit and >queue-depth \
                   transfers verified.\n"
      !xfers
  else (Printf.eprintf "spi_stress: %d FAILED\n" !fails; exit 1)
