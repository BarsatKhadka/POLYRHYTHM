(* gen.ml -- B2 whole-chip loopback firmware generator.

   Emits, for each RTL-loopback protocol, ONE firmware that both EMITS a waveform
   on chip output pin 0 (uo_out[0]) and SAMPLEs the LOOPED-BACK line on chip input
   pin 8 (uio_in[0]) -- the testbench rtl/pe_soc_loopback_tb.v physically wires
   uo_out[0] -> uio_in[0]. The single sequencer time-cursor walks a merged,
   strictly-increasing schedule of emit edges (on the P grid) and SAMPLE
   appointments (at bit centres), so emission and recognition happen in ONE run on
   the real integrated SoC (sequencer + widened PIFO + A3 SAMPLE path + A4 RX
   FIFO). No hand-written golden vectors: the firmware is built from the frozen ISA
   (lib/isa) and self-checked at the model level with the emulator (lib/emu) under
   the same loopback before it is handed to the RTL.

   Per sampled window w (bit centre = w*P + P/2):
     SET  p0 = level, delay 0        edge at w*P (now unchanged)
     LOAD P/2 ; SAMPLE mask 0x100    capture pin8 at w*P + P/2 (now -> w*P + P/2)
     SET  p1 = 0,     delay P/2      harmless advance to (w+1)*P (now -> (w+1)*P)
   Per non-sampled (framing) window:
     SET  p0 = level, delay P         edge at w*P, advance a full period

   The TB reads the captured bits back out over the A4 parallel port (ui_in[4]=rden,
   ui_in[5]=advance) -- a BLACK-BOX read that works identically on RTL and on the
   gate netlist -- and reconstructs the value LSB-in-sample-order. This generator
   prints, for each protocol, EXP = that reconstruction, which the TB asserts
   equals the recovered value. *)

open Isa

let samp_mask = 0x100   (* pin 8 = uio_in[0], the looped-back input *)
let drv_pin = 0         (* uo_out[0] : the emitted line *)
let nop_pin = 1         (* uo_out[1] : unobserved, used only to advance the cursor *)

(* a protocol: name, bit-period P (ticks), the emitted window levels in order, and
   a per-window "sampled?" flag. *)
type proto = {
  name : string;
  p : int;
  levels : int array;      (* 0/1 per window, in emission order *)
  sampled : bool array;    (* which windows carry a SAMPLE at their centre *)
  payload : int;           (* the intended protocol payload (for the human/semantics) *)
  semantics : string;
}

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
  (* 2-instruction spin so the pc parks instead of running off into memory *)
  let setc_idx = List.length !prog in
  add (setc ~counter:0 1);
  add (brnz ~counter:0 ~target:setc_idx);
  Array.of_list (List.rev !prog)

(* model-level loopback self-check: run once (idle input) to get pin0's waveform,
   then re-run feeding that waveform back on pin8, and reconstruct from captures. *)
let selfcheck _pr prog =
  let evs0 = (Emu.run prog).Emu.events in
  let input pin t =
    if pin = 8 then Emu.is_high (Emu.level_at evs0 ~idle:Emu.L0 ~pin:drv_pin ~t)
    else true
  in
  let caps = (Emu.run ~input prog).Emu.captures in
  let bits =
    List.filter_map (fun (tag, v) -> if tag = 1 then Some ((v lsr 8) land 1) else None) caps
  in
  let recovered =
    fst (List.fold_left (fun (a, k) b -> (a lor (b lsl k), k + 1)) (0, 0) bits)
  in
  (List.length bits, recovered)

let expected pr =
  (* EXP = sampled bits, in sample (emission) order, LSB-weighted. *)
  let k = ref 0 and acc = ref 0 in
  Array.iteri
    (fun w _ -> if pr.sampled.(w) then (acc := !acc lor (pr.levels.(w) lsl !k); incr k))
    pr.levels;
  (!acc, !k)

(* ---- protocol definitions ---- *)

(* UART-8N1, LSB-first: idle/start framing. Windows: start(0) + 8 data(LSB) + stop(1).
   Only the 8 data windows are sampled. *)
let uart payload =
  let data = Array.init 8 (fun i -> (payload lsr i) land 1) in
  let levels = Array.concat [ [| 0 |]; data; [| 1 |] ] in
  let sampled = Array.mapi (fun i _ -> i >= 1 && i <= 8) levels in
  { name = "uart_8n1"; p = 40; levels; sampled; payload;
    semantics = "UART-8N1 async frame (start/stop), LSB-first, P=40" }

(* Synchronous clocked byte, MSB-first: 8 data windows (bit7..bit0), all sampled. *)
let clk_byte_msb payload =
  let levels = Array.init 8 (fun i -> (payload lsr (7 - i)) land 1) in
  let sampled = Array.map (fun _ -> true) levels in
  { name = "clk_byte_msb"; p = 24; levels; sampled; payload;
    semantics = "synchronous clocked byte, MSB-first, P=24" }

(* 12-bit clocked word, LSB-first: 12 data windows, all sampled. 12*4+2 = 50 words,
   well inside the 64-word prog_mem (AW=6); fills 12 of the 16 RX FIFO slots. *)
let clk_word12_lsb payload =
  let levels = Array.init 12 (fun i -> (payload lsr i) land 1) in
  let sampled = Array.map (fun _ -> true) levels in
  { name = "clk_word12_lsb"; p = 20; levels; sampled; payload;
    semantics = "12-bit clocked word, LSB-first, P=20" }

(* --- more protocols on the same emit/SAMPLE-recover model (clocked / level-coded) --- *)

(* 12-bit clocked word, MSB-first (SPI-like), all sampled. (A sampled window is 4 prog words,
   so <=12 samples fit the 64-word flop prog-mem; 16-bit SPI needs the SRAM prog-mem variant.) *)
let spi12_msb payload =
  let levels = Array.init 12 (fun i -> (payload lsr (11 - i)) land 1) in
  { name = "spi12_msb"; p = 20; levels; sampled = Array.map (fun _ -> true) levels;
    payload; semantics = "12-bit clocked word, MSB-first (SPI), P=20" }

(* 9-bit UART / Modbus: start(0) + 9 data(LSB) + stop(1); 9 data windows sampled. *)
let uart9 payload =
  let data = Array.init 9 (fun i -> (payload lsr i) land 1) in
  let levels = Array.concat [ [| 0 |]; data; [| 1 |] ] in
  let sampled = Array.mapi (fun i _ -> i >= 1 && i <= 9) levels in
  { name = "uart9_modbus"; p = 40; levels; sampled; payload;
    semantics = "9-bit UART / Modbus async frame, LSB-first, P=40" }

(* APA102 LED byte: clocked MSB-first, all sampled (distinct period from SPI). *)
let apa102 payload =
  let levels = Array.init 8 (fun i -> (payload lsr (7 - i)) land 1) in
  { name = "apa102_byte"; p = 16; levels; sampled = Array.map (fun _ -> true) levels;
    payload; semantics = "APA102/clocked LED byte, MSB-first, P=16" }

(* JTAG TDI shift: clocked LSB-first, all sampled. *)
let jtag payload =
  let levels = Array.init 8 (fun i -> (payload lsr i) land 1) in
  { name = "jtag_tdi"; p = 28; levels; sampled = Array.map (fun _ -> true) levels;
    payload; semantics = "JTAG TDI shift, LSB-first, P=28" }

(* Manchester (IEEE 802.3): each payload bit -> two half-bit windows (1 -> hi,lo; 0 -> lo,hi).
   Sample BOTH half-windows; the recovered level sequence equals the half-bit pattern. *)
let manchester payload nbits =
  let halves = Array.make (nbits * 2) 0 in
  for i = 0 to nbits - 1 do
    let b = (payload lsr i) land 1 in
    halves.(2*i)   <- b;          (* first half  = bit *)
    halves.(2*i+1) <- 1 - b       (* second half = ~bit *)
  done;
  { name = "manchester8"; p = 20; levels = halves; sampled = Array.map (fun _ -> true) halves;
    payload; semantics = "Manchester (802.3) half-bit windows, P=20" }

(* A protocol family is a constructor + a list of payloads to sweep (edge cases + a few). *)
let byte_cases   = [ 0x00; 0xFF; 0x55; 0xAA; 0x01; 0x80; 0x53; 0xC3 ]
let word12_cases = [ 0x000; 0xFFF; 0x555; 0xAAA; 0xABC; 0x001; 0x800 ]
let _word16_cases = [ 0x0000; 0xFFFF; 0x5555; 0xAAAA; 0xBEEF; 0x0001; 0x8000 ]
let nib_cases    = [ 0x0; 0xF; 0x5; 0xA; 0x9 ]

(* name each payload variant distinctly so each gets its own hex + manifest entry *)
let suffix n = Printf.sprintf "_%x" n
let variants ctor cases =
  List.map (fun pay -> let pr = ctor pay in { pr with name = pr.name ^ suffix pay }) cases

let protos =
  variants uart byte_cases
  @ variants clk_byte_msb byte_cases
  @ variants spi12_msb word12_cases
  @ variants uart9 (word12_cases)             (* 9-bit payloads fit in the word12 case set *)
  @ variants apa102 byte_cases
  @ variants jtag byte_cases
  @ variants clk_word12_lsb word12_cases
  @ variants (fun p -> manchester p 6) [ 0x00; 0x3F; 0x15; 0x2A; 0x29; 0x10 ]  (* 6 bits -> 12 windows, fits *)
  @ variants (fun p -> { (clk_byte_msb p) with name = "nibble_bus"; p = 24 }) nib_cases

let () =
  let dir = if Array.length Sys.argv > 1 then Sys.argv.(1) else "." in
  let manifest = open_out (Filename.concat dir "manifest.txt") in
  Printf.printf "=== B2 loopback firmware generator (emit+recognise in ONE whole-chip run) ===\n";
  let any_fail = ref false in
  List.iter
    (fun pr ->
       let prog = build pr in
       let nwords = Array.length prog in
       let exp, nsamp = expected pr in
       let model_n, model_rec = selfcheck pr prog in
       let ok = model_n = nsamp && model_rec = exp in
       if not ok then any_fail := true;
       (* write the $readmemh program *)
       let hexpath = Filename.concat dir (pr.name ^ ".hex") in
       let oc = open_out hexpath in
       Array.iter (fun i -> Printf.fprintf oc "%08x\n" (Isa.encode i)) prog;
       close_out oc;
       (* reconstruct payload from EXP to confirm the protocol's semantics *)
       Printf.printf
         "  %-16s %-48s words=%-3d samples=%-2d EXP=0x%04X  model-loopback: %d bits -> 0x%04X  [%s]\n"
         pr.name pr.semantics nwords nsamp exp model_n model_rec
         (if ok then "OK" else "MODEL-MISMATCH");
       Printf.fprintf manifest "%s %d %d %d\n" pr.name nwords nsamp exp)
    protos;
  close_out manifest;
  if !any_fail then (Printf.eprintf "gen: model-level loopback self-check FAILED\n"; exit 1)
  else Printf.printf "\ngen: all firmwares built + model-loopback self-checked; manifest + .hex written to %s\n" dir
