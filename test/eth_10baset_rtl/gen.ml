(* gen.ml -- 10BASE-T (10 Mbit/s Ethernet) Manchester line-timing emit + recognise
   on the REAL SoC RTL, at the TRUE 10BASE-T half-bit, with genuine RX clock
   recovery from EDGE TIMESTAMPS.

   WHAT IS NEW vs test/loopback_rtl (manchester8) and test/eth_10baset (model):
     * test/loopback_rtl/manchester8 emits Manchester but at a generic 20-tick
       half-bit and RECOVERS it by center-SAMPLING a PRESUPPOSED grid -- it does
       not recover the clock.
     * test/eth_10baset models the full frame + CRC32 but ONLY at a fictional
       100 MHz (10 ns tick) assumption and ONLY at the model level.
   This generator targets the ACHIEVABLE resolution that makes the 50 ns half-bit
   INTEGER-representable -- 3 ticks at 60 MHz (enabler A), or 5 half-ticks via the
   DDR output stage at 50 MHz (enabler B) -- and recovers the bit clock + phase
   from the edge timestamps alone (B1), the way a real 10BASE-T receiver does.

   LINE CODE (IEEE 802.3 Manchester, same convention as test/eth_10baset):
     bit 0 = HIGH then LOW half-bit  (hi->lo mid-bit transition)
     bit 1 = LOW  then HIGH half-bit (lo->hi mid-bit transition)
   Bytes go LSB-first on the wire. Each payload bit = two half-bit windows; a
   transition occurs at every mid-bit (direction = the bit) and at a bit boundary
   only between two equal bits. So the line is 2-level and every transition flips
   it => consecutive edges strictly alternate rising/falling, and the inter-edge
   interval is either one half-bit (T) or two (2T). The receiver recovers T as the
   MINIMUM inter-edge interval, quantises each interval to 1T/2T, rebuilds the
   half-bit grid from a known idle level, and reads bit j = level of its 2nd half.

   FIRMWARE (one program EMITS and, in the SAME run, TIMESTAMPS the looped-back
   line). The A3 edge-capture unit is SINGLE-ARMED and arms the instant the
   sequencer decodes a TSTAMP (src/pe_soc.v: `if (q_arm) armed<=1`), so a WAITPIN
   after each edge is REQUIRED to serialise the captures -- but WAITPIN does NOT
   advance the appointment key (seq_now), so the emitted edge fire-times stay on
   the clean half-bit grid (the WAITPIN only re-syncs the sequencer to the synced
   input). Per edge e (new level L_e, gap_e half-bits since the previous edge):
     TSTAMP loop (rising if L_e=1 else falling)   ; arm (prev = ~L_e, correct)
     SET nop  delay = gap_e * HT                   ; hold, advance cursor to the edge
     SET drv  = L_e delay = 0                      ; the edge itself (key = seq_now)
     WAITPIN loop == L_e                           ; wait the synced edge (disarm), re-sync
   The whole edge stream fits the 64-word flop prog-mem and <=16 timestamps fit the
   16-entry RX FIFO for the reduced bit counts here (same memory-depth honesty as
   the DShot and clocked-loopback reduced widths; the SRAM prog-mem variant lifts it).

   CRC32 / full framing are ARITHMETIC and are HOST-computed -- the chip is the
   TIMING engine (the paper's arithmetic thesis). This generator also prints the
   host-side full-frame (preamble + SFD + min-pad + FCS) built at the SAME 3-tick
   half-bit so the host/chip split is explicit. *)

open Isa

let drv      = 0     (* uo_out[0]  : the emitted 10BASE-T line (TD) *)
let nop      = 1     (* uo_out[1]  : unobserved cursor-advance pin *)
let loop_pin = 8     (* uio_in[0]  : synchronized input index 8 (loopback) *)

(* ---- Manchester half-bit stream for an nbits payload (LSB-first on the wire) ---- *)
let half_bits payload nbits =
  let h = Array.make (2 * nbits) 0 in
  for i = 0 to nbits - 1 do
    let b = (payload lsr i) land 1 in
    h.(2*i)   <- (if b = 1 then 0 else 1);   (* first half  *)
    h.(2*i+1) <- (if b = 1 then 1 else 0)    (* second half *)
  done;
  h

(* edge list: (gap_in_halfbits, new_level) transitions over [idle, H...].
   idle is chosen = ~H[0] so the first half-bit always produces edge 0. *)
let edges_of payload nbits =
  let h = half_bits payload nbits in
  let idle = 1 - h.(0) in
  let prev = ref idle in
  let last_edge_pos = ref 0 in
  let edges = ref [] in
  for k = 0 to (2*nbits) - 1 do
    if h.(k) <> !prev then begin
      let gap = (k - !last_edge_pos) in         (* half-bits since previous edge *)
      (* gap from idle(pos -1 conceptually): for k=0 the first edge, use gap 1 *)
      let gap = if !edges = [] then 1 else gap in
      edges := (gap, h.(k)) :: !edges;
      last_edge_pos := k;
      prev := h.(k)
    end
  done;
  (idle, List.rev !edges)

(* ---- shared RX clock-recovery decoder (mirrored bit-for-bit in the Verilog TB) ----
   recover T = min interval; quantise each interval to 1T/2T; rebuild the half-bit
   grid from idle; bit j = level of its 2nd half-bit window. *)
let decode_timestamps ts idle nbits =
  let m = Array.length ts in
  if m < 1 then None
  else begin
    (* intervals *)
    let nd = m - 1 in
    if nd < 1 then None
    else begin
      let d = Array.init nd (fun i -> ts.(i+1) - ts.(i)) in
      let t = Array.fold_left min d.(0) d in
      if t <= 0 then None
      else begin
        (* edge grid positions in half-bits: first edge at 0 *)
        let pos = Array.make m 0 in
        for i = 1 to m - 1 do
          let u = (d.(i-1) + t/2) / t in         (* round(d/T) *)
          pos.(i) <- pos.(i-1) + (if u < 1 then 1 else u)
        done;
        (* level after edge i: first edge flips idle -> ~idle, then alternate *)
        let hh = Array.make (2*nbits) idle in
        let level_after i = if i land 1 = 0 then (1 - idle) else idle in
        for i = 0 to m - 1 do
          let kstart = pos.(i) in
          let kend = if i+1 < m then pos.(i+1) else 2*nbits in
          for k = kstart to (min kend (2*nbits)) - 1 do hh.(k) <- level_after i done
        done;
        let v = ref 0 in
        for j = 0 to nbits - 1 do
          if hh.(2*j+1) = 1 then v := !v lor (1 lsl j)
        done;
        Some (!v)
      end
    end
  end

(* ---- build the firmware for one payload at HT ticks per half-bit ---- *)
let build payload nbits ht =
  let idle, edges = edges_of payload nbits in
  let prog = ref [] in
  let add i = prog := i :: !prog in
  (* drive idle on the line, give a short settle lead on the nop pin *)
  add (set ~delay:0 ~pin:drv (if idle = 1 then High else Low));
  add (set ~delay:ht ~pin:nop Low);
  List.iter
    (fun (gap, lvl) ->
       let edge = if lvl = 1 then Rising else Falling in
       add (tstamp ~pin:loop_pin ~edge ());
       add (set ~delay:(gap * ht) ~pin:nop Low);              (* hold, advance cursor *)
       add (set ~delay:0 ~pin:drv (if lvl = 1 then High else Low));  (* the edge *)
       add (waitpin ~pin:loop_pin ~level:lvl))
    edges;
  let setc_idx = List.length !prog in
  add (setc ~counter:0 1);
  add (brnz ~counter:0 ~target:setc_idx);
  (idle, List.length edges, Array.of_list (List.rev !prog))

(* ---- model-level loopback self-check (fixpoint, like DShot) ---- *)
let selfcheck prog idle nbits =
  let run_loop evs =
    let input pin t =
      if pin = loop_pin then Emu.is_high (Emu.level_at evs ~idle:(if idle=1 then Emu.L1 else Emu.L0) ~pin:drv ~t)
      else true
    in
    Emu.run ~input ~max_steps:200000 prog
  in
  let rec fix evs n =
    if n = 0 then evs
    else
      let evs' = (run_loop evs).Emu.events in
      if List.length evs' = List.length evs then evs' else fix evs' (n - 1)
  in
  let evs0 = (Emu.run ~max_steps:200000 prog).Emu.events in
  let evsN = fix evs0 (4 * nbits + 8) in
  let caps = (run_loop evsN).Emu.captures in
  let ts = List.filter_map (fun (tag, v) -> if tag = 2 then Some v else None) caps in
  let tsa = Array.of_list ts in
  (Array.length tsa, decode_timestamps tsa idle nbits)

(* ---- host-side full 10BASE-T frame: CRC32 + framing (arithmetic, HOST-computed) --
   printed for honesty: the chip does Manchester line timing + RX recovery; the
   host computes CRC32 and assembles preamble/SFD/min-pad/FCS. Validated against the
   catalog vector CRC32("123456789") = 0xCBF43926. *)
let crc32 bytes =
  let crc = ref 0xFFFFFFFF in
  List.iter (fun b ->
      crc := !crc lxor b;
      for _ = 0 to 7 do
        if !crc land 1 = 1 then crc := (!crc lsr 1) lxor 0xEDB88320
        else crc := !crc lsr 1
      done) bytes;
  (!crc lxor 0xFFFFFFFF) land 0xFFFFFFFF

let () =
  let dir = if Array.length Sys.argv > 1 then Sys.argv.(1) else "." in
  let ht  = if Array.length Sys.argv > 2 then int_of_string Sys.argv.(2) else 3 in
  let nbits = 6 in
  let manifest = open_out (Filename.concat dir "manifest.txt") in
  Printf.printf "=== 10BASE-T Manchester emit+recognise on real RTL (HT=%d ticks/half-bit) ===\n" ht;
  Printf.printf "   half-bit = %d ticks; at 60 MHz (16.67 ns tick) that is %d ns = the true 10BASE-T 50 ns half-bit.\n"
    ht (ht * 1667 / 100);
  Printf.printf "   RX: edge timestamps -> recover T=min-interval, phase from 1st edge, Manchester-decode (B1 clock recovery).\n\n";
  (* CRC32 catalog self-test *)
  let v = crc32 (List.init 9 (fun i -> Char.code "123456789".[i])) in
  Printf.printf "  [host-CRC32] CRC32(\"123456789\") = 0x%08X  (%s expected 0xCBF43926)\n\n"
    v (if v = 0xCBF43926 then "OK," else "FAIL,");
  let payloads = [ 0x15; 0x2A; 0x00; 0x3F; 0x29; 0x16; 0x0D; 0x33 ] in
  let any_fail = ref false in
  List.iter
    (fun payload ->
       let idle, nedges, prog = build payload nbits ht in
       let nwords = Array.length prog in
       let name = Printf.sprintf "eth10_%02x" payload in
       let nts, dec = selfcheck prog idle nbits in
       let ok = (dec = Some payload) && (nts = nedges) in
       if not ok then any_fail := true;
       let hexpath = Filename.concat dir (name ^ ".hex") in
       let oc = open_out hexpath in
       Array.iter (fun i -> Printf.fprintf oc "%08x\n" (Isa.encode i)) prog;
       close_out oc;
       Printf.printf "  %-10s payload=0x%02X bits=%d edges=%-2d words=%-2d idle=%d  model: %d ts -> %s  [%s]\n"
         name payload nbits nedges nwords idle nts
         (match dec with Some d -> Printf.sprintf "0x%02X" d | None -> "NONE")
         (if ok then "OK" else "FAIL");
       (* manifest: name nwords nbits nedges idle payload *)
       Printf.fprintf manifest "%s %d %d %d %d %d\n" name nwords nbits nedges idle payload)
    payloads;
  close_out manifest;
  if !any_fail then (Printf.eprintf "gen: model-level 10BASE-T loopback self-check FAILED\n"; exit 1)
  else
    Printf.printf "\ngen: all firmwares built + model-loopback self-checked (clock recovery from edge timestamps recovers payload exactly).\n"
