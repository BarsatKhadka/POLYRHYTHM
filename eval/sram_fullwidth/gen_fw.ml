(* gen_fw.ml -- FULL-WIDTH loopback firmware generator for the SRAM (512-word)
   program memory. Same emit+SAMPLE-recognise model as test/loopback_rtl/gen.ml,
   but at FULL protocol width -- SPI-16, Manchester-8, 16-bit clocked word -- which
   each need >64 program words (16 samples * 4 words + 2 spin = 66 words) and so do
   NOT fit the 64-word FLOP program memory. They fit the 512-word SRAM program
   memory. 16 samples == the 16-entry RX FIFO exactly, so the recognise side is NOT
   RX-FIFO-limited for these (unlike DShot-16, which needs 32 captures). Self-checked
   at the model level with the emulator under the same loopback before handoff. *)

open Isa

let samp_mask = 0x100
let drv_pin = 0
let nop_pin = 1

type proto = { name:string; p:int; levels:int array; sampled:bool array;
               payload:int; semantics:string }

let build pr =
  let prog = ref [] in
  let add i = prog := i :: !prog in
  Array.iteri
    (fun w lvl ->
       let v = if lvl = 1 then High else Low in
       if pr.sampled.(w) then begin
         add (set ~delay:0 ~pin:drv_pin v);
         add (load (pr.p / 2));
         add (sample ~mask:samp_mask ());
         add (set ~delay:(pr.p / 2) ~pin:nop_pin Low)
       end else
         add (set ~delay:pr.p ~pin:drv_pin v))
    pr.levels;
  let setc_idx = List.length !prog in
  add (setc ~counter:0 1);
  add (brnz ~counter:0 ~target:setc_idx);
  Array.of_list (List.rev !prog)

let selfcheck _pr prog =
  let evs0 = (Emu.run prog).Emu.events in
  let input pin t =
    if pin = 8 then Emu.is_high (Emu.level_at evs0 ~idle:Emu.L0 ~pin:drv_pin ~t)
    else true in
  let caps = (Emu.run ~input prog).Emu.captures in
  let bits = List.filter_map
      (fun (tag, v) -> if tag = 1 then Some ((v lsr 8) land 1) else None) caps in
  let recovered =
    fst (List.fold_left (fun (a,k) b -> (a lor (b lsl k), k+1)) (0,0) bits) in
  (List.length bits, recovered)

let expected pr =
  let k = ref 0 and acc = ref 0 in
  Array.iteri
    (fun w _ -> if pr.sampled.(w) then (acc := !acc lor (pr.levels.(w) lsl !k); incr k))
    pr.levels;
  (!acc, !k)

(* ---- FULL-WIDTH protocol constructors ---- *)

(* 16-bit clocked word, MSB-first (SPI-16), all 16 sampled. 16*4+2 = 66 words > 64. *)
let spi16_msb payload =
  let levels = Array.init 16 (fun i -> (payload lsr (15 - i)) land 1) in
  { name="spi16_msb"; p=20; levels; sampled=Array.map (fun _->true) levels;
    payload; semantics="16-bit clocked word, MSB-first (SPI-16), P=20" }

(* 16-bit clocked word, LSB-first, all sampled. 66 words > 64. *)
let clk_word16_lsb payload =
  let levels = Array.init 16 (fun i -> (payload lsr i) land 1) in
  { name="clk_word16_lsb"; p=20; levels; sampled=Array.map (fun _->true) levels;
    payload; semantics="16-bit clocked word, LSB-first, P=20" }

(* Manchester, full 8 bits -> 16 half-bit windows, all sampled. 16*4+2 = 66 words > 64. *)
let manchester8 payload =
  let nbits = 8 in
  let halves = Array.make (nbits*2) 0 in
  for i = 0 to nbits-1 do
    let b = (payload lsr i) land 1 in
    halves.(2*i) <- b; halves.(2*i+1) <- 1 - b
  done;
  { name="manchester8"; p=20; levels=halves; sampled=Array.map (fun _->true) halves;
    payload; semantics="Manchester (802.3) full 8-bit = 16 half-bit windows, P=20" }

let suffix n = Printf.sprintf "_%x" n
let variants ctor cases =
  List.map (fun pay -> let pr = ctor pay in { pr with name = pr.name ^ suffix pay }) cases

let word16 = [ 0x0000; 0xFFFF; 0x5555; 0xAAAA; 0xBEEF; 0x8001 ]
let byte8  = [ 0x00; 0xFF; 0x55; 0xAA; 0x5A ]

let protos =
  variants spi16_msb word16
  @ variants clk_word16_lsb word16
  @ variants manchester8 byte8

let () =
  let dir = if Array.length Sys.argv > 1 then Sys.argv.(1) else "." in
  let manifest = open_out (Filename.concat dir "manifest.txt") in
  Printf.printf "=== FULL-WIDTH SRAM loopback generator (>64 words -> needs 512-word SRAM prog mem) ===\n";
  let any_fail = ref false in
  List.iter (fun pr ->
      let prog = build pr in
      let nwords = Array.length prog in
      let exp, nsamp = expected pr in
      let model_n, model_rec = selfcheck pr prog in
      let ok = model_n = nsamp && model_rec = exp in
      if not ok then any_fail := true;
      let hexpath = Filename.concat dir (pr.name ^ ".hex") in
      let oc = open_out hexpath in
      Array.iter (fun i -> Printf.fprintf oc "%08x\n" (Isa.encode i)) prog;
      close_out oc;
      Printf.printf "  %-18s %-52s words=%-3d samples=%-2d EXP=0x%04X  model: %d bits -> 0x%04X  [%s]\n"
        pr.name pr.semantics nwords nsamp exp model_n model_rec
        (if ok then "OK" else "MODEL-MISMATCH");
      Printf.fprintf manifest "%s %d %d %d\n" pr.name nwords nsamp exp)
    protos;
  close_out manifest;
  if !any_fail then (Printf.eprintf "gen_fw: model self-check FAILED\n"; exit 1)
  else Printf.printf "\ngen_fw: all full-width firmwares built + model-loopback self-checked -> %s\n" dir
