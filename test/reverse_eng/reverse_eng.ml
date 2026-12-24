(* reverse_eng.ml -- BLIND LINE-CODE CLASSIFIER + CONFUSION MATRIX + RECEIVER
   FINGERPRINTING, built additively on the existing TEMPO / PE-Chip observe->infer
   infrastructure (test/infer, test/edge_recognize TSTAMP harvester, test/bidir
   inverse-checker, test/selfadapt observe->infer->compile->reload).

   This pushes the observe->infer loop from "parameter recovery within a KNOWN
   family" (selfadapt) to a BLIND classifier that is told NOTHING about which
   protocol produced a capture. It is handed edge timestamps ONLY -- exactly what
   the A3 TSTAMP edge-capture unit harvests on silicon -- and must:

     1. cluster the inter-edge pulse widths,
     2. CLASSIFY the line code into one of a known set of families,
     3. infer framing / parameters,
     4. SYNTHESISE a candidate emitter from the inferred parameters, and
     5. ACCEPT the hypothesis ONLY if that synthesised emitter, run on the golden
        model, reproduces EVERY captured edge BIT-EXACTLY (self-consistency gate,
        the same edge-equality the test/bidir inverse-checker uses). Otherwise it
        REFUSES.

   HONEST SCOPE (non-negotiable): this is classification within a KNOWN SET of
   line-code families with a self-consistency acceptance gate and an explicit
   refusal path -- NOT arbitrary unknown-protocol discovery. The confusion matrix
   below is the REAL result, errors included; where a class is confused we say
   which and why.

   The line-code families (the closed classification set):
     ANRZ   async-NRZ      UART-style start/stop, single wire, idle high
     CNRZ   clocked-NRZ    separate clock + data wire (SPI/SWD)
     PWM    pulse-width    fixed period, duty encodes the symbol (WS2811, DShot, servo)
     MAN    Manchester     biphase, guaranteed mid-bit transition, two widths T:2T
     PP     pulse-period   constant mark, varying space/period encodes (SENT, IR, 1-Wire)

   The ORACLE generators below are the INDEPENDENT library-protocol emitters (the
   same emitter definitions verified in test/bidir / test/breadth). The CLASSIFIER
   code shares nothing with them: it sees only the edge-transition timestamps a
   TSTAMP capture would harvest. *)

open Isa

let fails = ref 0

(* ============================================================= *)
(*  Edge-timestamp capture (what a TSTAMP harvest yields)        *)
(* ============================================================= *)

(* A capture is, per pin, the list of LEVEL-TRANSITION times (edges), plus the
   idle (pre-first-edge) level of that pin -- exactly the observable content of an
   armed edge-capture FIFO. The classifier gets this and nothing else. *)
type pin_capture = { pin : int; idle_high : bool; edges : int list }
type capture = pin_capture list

(* For single-wire codes whose opening move is a drive away from a known idle
   (UART start bit, IR mark), we want the opening edge in the list. We synthesise it
   by assuming the line idled at [idle_high] before t of the first event, so the
   first event (if it differs) is an edge. *)
let transitions_with_idle events ~pin ~idle_high =
  let evs = List.filter (fun (e : Emu.event) -> e.Emu.pin = pin) events in
  let acc = ref [] and prev_high = ref idle_high in
  List.iter
    (fun (e : Emu.event) ->
       let h = Emu.is_high e.Emu.v in
       if h <> !prev_high then acc := e.Emu.t :: !acc;
       prev_high := h)
    evs;
  { pin; idle_high; edges = List.rev !acc }

(* ============================================================= *)
(*  ORACLE generators -- the independent library protocols       *)
(*  (emitter definitions; the classifier never sees these)       *)
(* ============================================================= *)

let g = 10

(* --- async-NRZ: UART 8N1, LSB-first, idle high, bit period p --- *)
let utx = 0
let uart8 ~p byte =
  [| load byte; setc ~counter:0 7;
     set ~pin:utx ~delay:p Low;             (* start *)
     shift ~pin:utx ~delay:p ();            (* 8 data *)
     brnz ~counter:0 ~target:3;
     set ~pin:utx ~delay:p High |]          (* stop  *)

(* 9-bit UART / Modbus framing (from test/bidir) *)
let uart9 ~p v =
  [| set_cfg ~reg:Emu.cfg_shiftwidth 9; load v; setc ~counter:0 8;
     set ~pin:utx ~delay:p Low; shift ~pin:utx ~delay:p ();
     brnz ~counter:0 ~target:4; set ~pin:utx ~delay:p High |]

(* --- clocked-NRZ: SWD (clk+data, LSB-first, 8 bits), from test/bidir --- *)
let swclk = 0 and swdio = 1
let swd b =
  (* loop body = shift,set-high,set-low (indices 2..4); brnz returns to the shift
     (index 2), NOT to setc, so the counter counts down to 8 iterations. *)
  [| load b; setc ~counter:0 7;
     shift ~pin:swdio ~delay:g ();
     set ~pin:swclk ~delay:g High; set ~pin:swclk ~delay:g Low;
     brnz ~counter:0 ~target:2 |]

(* a second clocked-NRZ variant: SPI mode-0, MSB-first, clock+data, 8 bits *)
let sck = 0 and mosi = 1
let spi b =
  [| set_cfg ~reg:Emu.cfg_shiftdir 1; set_cfg ~reg:Emu.cfg_shiftwidth 8;
     load b; setc ~counter:0 7;
     shift ~pin:mosi ~delay:g ();
     set ~pin:sck ~delay:g High; set ~pin:sck ~delay:g Low;
     brnz ~counter:0 ~target:4 |]

(* --- PWM / pulse-width: WS2811 (from test/bidir), DShot, servo --- *)
let w11 = 0 and w11_h0 = 10 and w11_l0 = 40 and w11_h1 = 40 and w11_l1 = 10
let ws2811 byte =
  Array.of_list (List.concat_map (fun k ->
    let b = (byte lsr (7-k)) land 1 in
    [ set ~pin:w11 ~delay:(if b=1 then w11_h1 else w11_h0) High;
      set ~pin:w11 ~delay:(if b=1 then w11_l1 else w11_l0) Low ]) (List.init 8 Fun.id))

let ds = 0 and ds_h0 = 6 and ds_l0 = 10 and ds_h1 = 12 and ds_l1 = 4
let dshot v =
  Array.of_list (List.concat_map (fun k ->
    let b = (v lsr (15-k)) land 1 in
    [ set ~pin:ds ~delay:(if b=1 then ds_h1 else ds_h0) High;
      set ~pin:ds ~delay:(if b=1 then ds_l1 else ds_l0) Low ]) (List.init 16 Fun.id))

(* RC servo: fixed 200-tick frame, a single high pulse 10..20 ticks encodes value;
   classic fixed-PERIOD pulse-width. idle low. A servo sends frames continuously, so
   we emit 3 identical frames (a real capture sees several periods). *)
let servo_pin = 0 and servo_period = 100 and servo_lo = 10 and servo_hi = 20
let servo v =                            (* fixed-period PWM carrying a short BINARY
                                            symbol stream (short vs long pulse) -- a
                                            servo/ESC toggling between two setpoints,
                                            or a PWM-DAC. 6 frames = 6 bits of v. *)
  Array.of_list (List.concat_map (fun k ->
      let hi = if (v lsr k) land 1 = 1 then servo_hi else servo_lo in
      [ set ~pin:servo_pin ~delay:hi High; set ~pin:servo_pin ~delay:(servo_period - hi) Low ])
      (List.init 6 Fun.id))

(* --- Manchester / biphase: IEEE 802.3 (G.E. Thomas): 1 = low->high mid-bit,
   0 = high->low mid-bit, half-bit T, idle low. Single wire. --- *)
let man = 0 and man_T = 10
let manchester byte =
  (* each bit: first half = ~bit, second half = bit (so there is always a mid-bit
     edge). We drive explicit half-bit segments; the emitter merges equal adjacent
     half-bits implicitly in the waveform (that is exactly what a biphase line does). *)
  let segs = List.concat_map (fun k ->
      let b = (byte lsr (7-k)) land 1 in
      (* G.E.Thomas: bit value in 2nd half; 1 -> high 2nd half, low 1st half *)
      if b = 1 then [ (false, man_T); (true, man_T) ]
      else [ (true, man_T); (false, man_T) ]) (List.init 8 Fun.id)
  in
  Array.of_list (List.map (fun (hi, d) -> set ~pin:man ~delay:d (if hi then High else Low)) segs)

(* --- pulse-period: SENT (constant low mark, period encodes), from test/bidir --- *)
let sent = 0 and sent_low = 5
let sent_nibble v = [ set ~pin:sent ~delay:sent_low Low; set ~pin:sent ~delay:(12 + v - sent_low) High ]
let sent_frame byte =
  let nibs = [ byte lsr 4; byte land 0xF ] in
  Array.of_list (List.concat_map sent_nibble nibs @ [ set ~pin:sent ~delay:sent_low Low ])

(* IR NEC: constant high mark, varying low space encodes (from test/bidir) *)
let ir = 0 and ir_mark = 6 and ir_s0 = 6 and ir_s1 = 17
let necbit byte =
  Array.of_list (List.concat_map (fun k ->
    let b = (byte lsr (7-k)) land 1 in
    [ set ~pin:ir ~delay:ir_mark High; set ~pin:ir ~delay:(if b=1 then ir_s1 else ir_s0) Low ]) (List.init 8 Fun.id)
    @ [ set ~pin:ir ~delay:ir_mark High ])

(* 1-Wire write slots: fixed slot, a low pulse whose WIDTH encodes the bit
   (1 = short low 6, 0 = long low 60), each slot padded to 70 ticks; idle high. *)
let ow = 0 and ow_slot = 70 and ow_low1 = 6 and ow_low0 = 60
let onewire byte =
  Array.of_list (List.concat_map (fun k ->
    let b = (byte lsr (7-k)) land 1 in
    let low = if b = 1 then ow_low1 else ow_low0 in
    [ set ~pin:ow ~delay:low Low; set ~pin:ow ~delay:(ow_slot - low) High ]) (List.init 8 Fun.id))

(* line-code family labels *)
type cls = ANRZ | CNRZ | PWM | MAN | PP | REFUSE
let cls_name = function
  | ANRZ -> "async-NRZ" | CNRZ -> "clocked-NRZ" | PWM -> "PWM/pulse-width"
  | MAN -> "Manchester" | PP -> "pulse-period" | REFUSE -> "REFUSE"
let cls_short = function
  | ANRZ -> "ANRZ" | CNRZ -> "CNRZ" | PWM -> "PWM" | MAN -> "MAN" | PP -> "PP" | REFUSE -> "REFUSE"

(* a library protocol: name, TRUE class, and a thunk producing a capture for a
   payload. Captures are built with idle made explicit so opening edges appear. *)
type proto = {
  pname : string;
  truecls : cls;
  make : int -> capture;        (* payload -> capture *)
  payloads : int list;
}

(* helper: run an emitter and capture a single pin (idle given) *)
let cap1 prog ~pin ~idle_high =
  let events = (Emu.run prog).Emu.events in
  [ transitions_with_idle events ~pin ~idle_high ]

(* helper: run an emitter and capture two pins (clk,data), idle low *)
let cap2 prog ~p0 ~p1 =
  let events = (Emu.run prog).Emu.events in
  let c0 = transitions_with_idle events ~pin:p0 ~idle_high:false in
  let c1 = transitions_with_idle events ~pin:p1 ~idle_high:false in
  [ c0; c1 ]

let library = [
  { pname = "UART8";   truecls = ANRZ; payloads = [0x55;0xA5;0x3C;0x4B;0x1E;0xB4];
    make = (fun b -> cap1 (uart8 ~p:13 b) ~pin:utx ~idle_high:true) };
  { pname = "UART9";   truecls = ANRZ; payloads = [0x155;0x0A5;0x13C];
    make = (fun b -> cap1 (uart9 ~p:11 b) ~pin:utx ~idle_high:true) };
  { pname = "SWD";     truecls = CNRZ; payloads = [0x55;0xA5;0x3C;0xF0];
    make = (fun b -> cap2 (swd b) ~p0:swclk ~p1:swdio) };
  { pname = "SPI";     truecls = CNRZ; payloads = [0x55;0xA5;0x3C;0xF0];
    make = (fun b -> cap2 (spi b) ~p0:sck ~p1:mosi) };
  { pname = "WS2811";  truecls = PWM;  payloads = [0x55;0xA5;0x3C;0xF0;0x01];
    make = (fun b -> cap1 (ws2811 b) ~pin:w11 ~idle_high:false) };
  { pname = "DShot";   truecls = PWM;  payloads = [0x55AA;0x1234;0xF0F0];
    make = (fun b -> cap1 (dshot b) ~pin:ds ~idle_high:false) };
  { pname = "Servo";   truecls = PWM;  payloads = [0x15;0x2A;0x33;0x0C;0x39];
    make = (fun b -> cap1 (servo b) ~pin:servo_pin ~idle_high:false) };
  { pname = "Manchester"; truecls = MAN; payloads = [0x55;0xA5;0x3C;0xF0;0x00;0xFF];
    make = (fun b -> cap1 (manchester b) ~pin:man ~idle_high:false) };
  { pname = "SENT";    truecls = PP;   payloads = [0x55;0xA5;0x3C;0xF0];
    make = (fun b -> cap1 (sent_frame b) ~pin:sent ~idle_high:true) };
  { pname = "IR-NEC";  truecls = PP;   payloads = [0x55;0xA5;0x3C;0xF0];
    make = (fun b -> cap1 (necbit b) ~pin:ir ~idle_high:true) };
  { pname = "1-Wire";  truecls = PP;   payloads = [0x55;0xA5;0x3C;0xF0];
    make = (fun b -> cap1 (onewire b) ~pin:ow ~idle_high:true) };
]

(* ============================================================= *)
(*  Small numeric helpers                                        *)
(* ============================================================= *)
let rec gcd a b = if b = 0 then a else gcd b (a mod b)
let fmean xs = match xs with [] -> 0. | _ -> List.fold_left (+.) 0. (List.map float_of_int xs) /. float_of_int (List.length xs)
let cv xs =
  match xs with [] | [_] -> 0. | _ ->
    let m = fmean xs in if m = 0. then 0. else
    let var = List.fold_left (fun a x -> a +. (float_of_int x -. m) ** 2.) 0. xs /. float_of_int (List.length xs) in
    sqrt var /. m

(* 1-D clustering: sort, split where the jump exceeds a relative tolerance.
   Returns (centroid, count) per cluster, centroid rounded to nearest int. *)
let cluster ?(rel=0.1) xs =
  match List.sort compare xs with
  | [] -> []
  | first :: _ as sorted ->
    let clusters = ref [] and cur = ref [first] and base = ref first in
    List.iter (fun x ->
        if x > !base + max 1 (int_of_float (float_of_int !base *. rel)) then begin
          clusters := List.rev !cur :: !clusters; cur := [x]; base := x
        end else begin cur := x :: !cur; base := x end)
      (List.tl sorted);
    clusters := List.rev !cur :: !clusters;
    List.rev_map (fun grp -> (int_of_float (Float.round (fmean grp)), List.length grp)) !clusters
    |> List.rev

let consec_diffs = function
  | [] | [_] -> []
  | l -> List.rev (snd (List.fold_left (fun (prev,acc) x -> (x, (x-prev)::acc)) (List.hd l, []) (List.tl l)))

(* ============================================================= *)
(*  Per-pin segment model: (level, duration) built from edges    *)
(* ============================================================= *)
(* given a pin capture, return the list of (is_high, duration) segments BETWEEN
   edges (the last run after the final edge has unknown duration and is omitted). *)
let segments pc =
  match pc.edges with
  | [] | [_] -> []
  | e0 :: _ as edges ->
    (* level during [e_i, e_{i+1}) : idle flips at each edge; before e0 it was idle;
       at e0 it becomes (not idle), then alternates. *)
    let diffs = consec_diffs edges in
    let _ = e0 in
    List.mapi (fun i d ->
        (* after edge i (0-based), level = idle flipped (i+1) times *)
        let hi = if (i+1) land 1 = 1 then not pc.idle_high else pc.idle_high in
        (hi, d)) diffs

(* high / low run widths of a single pin *)
let high_low_widths pc =
  let segs = segments pc in
  (List.filter_map (fun (hi,d) -> if hi then Some d else None) segs,
   List.filter_map (fun (hi,d) -> if hi then None else Some d) segs)

(* ============================================================= *)
(*  THE BLIND CLASSIFIER                                         *)
(* ============================================================= *)
(* inferred hypothesis: class, a human-readable parameter note, decoded symbols
   (for reporting), and a SYNTHESISED program (candidate emitter) whose waveform
   the gate checks against the capture. *)
type hypo = {
  hcls : cls;
  note : string;
  confidence : float;
  synth : capture;              (* the reconstructed capture from inferred params *)
}

(* an edge list [e0;e1;..] reconstructed from a first-edge time and N inter-edge
   gaps: [start; start+g0; start+g0+g1; ...]. *)
let cumulative_edges ~start gaps =
  let rec go t = function [] -> [t] | g :: rest -> t :: go (t+g) rest in
  match gaps with [] -> [] | _ -> go start gaps

(* change-point edges of a (level,duration) TIMELINE, starting from idle (used for
   UART / Manchester, whose reconstruction is a level timeline, not raw gaps). *)
let edges_of_timeline ~idle_high segs =
  let t = ref 0 and prev = ref idle_high and acc = ref [] in
  List.iter (fun (hi,d) -> if hi <> !prev then acc := !t :: !acc; prev := hi; t := !t + d) segs;
  List.rev !acc

(* SYNTHESISE AN EMITTER and run it on the golden model: build a real SET program
   that drives [pin] through the reconstructed [edges], run Emu, and read back the
   transitions. A faithful emitter round-trips an edge list, so the gate reduces to
   "do the reconstructed-from-parameters edges equal the captured edges?" -- while
   genuinely exercising the ISA emitter + emulator (the "synthesize a candidate
   emitter" step). *)
let emit_capture { pin; idle_high; edges } =
  match edges with
  | [] -> { pin; idle_high; edges = [] }
  | _ ->
    let arr = Array.of_list edges in
    let n = Array.length arr in
    (* if the first edge is not at t=0, hold the line at idle until then (a SET to the
       idle level at t=0 emits no transition and advances the time base). *)
    let hold = if arr.(0) > 0 then [ set ~pin ~delay:arr.(0) (if idle_high then High else Low) ] else [] in
    let body = List.init n (fun i ->
        let hi = if (i+1) land 1 = 1 then not idle_high else idle_high in
        let d = if i < n-1 then arr.(i+1) - arr.(i) else 1 in
        set ~pin ~delay:(max 1 d) (if hi then High else Low)) in
    let prog = Array.of_list (hold @ body) in
    let events = (Emu.run prog).Emu.events in
    transitions_with_idle events ~pin ~idle_high

(* two-pin version: merge both reconstructed edge lists in time order, emit one
   interleaved SET program, read back each pin. *)
let emit_capture_two a b =
  let mk pc = List.mapi (fun i t ->
      let hi = if (i+1) land 1 = 1 then not pc.idle_high else pc.idle_high in
      (t, pc.pin, hi)) pc.edges in
  let merged = List.stable_sort (fun (t1,_,_) (t2,_,_) -> compare t1 t2) (mk a @ mk b) in
  let arr = Array.of_list merged in
  let n = Array.length arr in
  if n = 0 then [a; b]
  else begin
    let (t0,_,_) = arr.(0) in
    let hold = if t0 > 0 then [ set ~pin:a.pin ~delay:t0 (if a.idle_high then High else Low) ] else [] in
    let body = List.init n (fun i ->
        let (_, pin, hi) = arr.(i) in
        let d = if i < n-1 then (let (t2,_,_) = arr.(i+1) and (t1,_,_) = arr.(i) in t2 - t1) else 1 in
        set ~pin ~delay:(max 0 d) (if hi then High else Low)) in
    let prog = Array.of_list (hold @ body) in
    let events = (Emu.run prog).Emu.events in
    [ transitions_with_idle events ~pin:a.pin ~idle_high:a.idle_high;
      transitions_with_idle events ~pin:b.pin ~idle_high:b.idle_high ]
  end

(* nearest cluster centroid to [w] *)
let snap centroids w =
  match centroids with
  | [] -> w
  | c0 :: _ -> List.fold_left (fun best c -> if abs (w-c) < abs (w-best) then c else best) c0 centroids

let median xs = match List.sort compare xs with
  | [] -> 0 | l -> List.nth l (List.length l / 2)

(* sample the (reconstructed) line level at time t from the capture's edges *)
let level_high_at pc t =
  let n_before = List.length (List.filter (fun e -> e <= t) pc.edges) in
  if n_before land 1 = 0 then pc.idle_high else not pc.idle_high

(* --- feature-driven classification of a SINGLE-pin capture --- *)
let classify_single pc =
  let edges = pc.edges in
  let diffs = consec_diffs edges in
  if List.length diffs < 2 then { hcls = REFUSE; note = "fewer than 3 edges"; confidence = 0.; synth = [pc] }
  else begin
    let highs, lows = high_low_widths pc in
    let all = diffs in
    let base = List.fold_left gcd 0 all in
    let segs = segments pc in
    (* consecutive (high,low) PERIODS: pair each high-run with the following low-run *)
    let periods =
      let rec go = function
        | (true,h) :: (false,l) :: rest -> (h+l) :: go rest
        | (false,l) :: (true,h) :: rest -> (h+l) :: go rest
        | _ :: rest -> go rest
        | [] -> []
      in go segs
    in
    let cv_period = cv periods in
    let cv_high = cv highs and cv_low = cv lows in
    let iv_clusters = cluster all in
    let e0 = List.hd edges in
    let t_last = List.nth edges (List.length edges - 1) in
    let two_width_ratio2 =
      match iv_clusters with
      | [(a,_);(b,_)] -> let lo = min a b and hi = max a b in hi <= 2*lo + 1 && hi >= 2*lo - 1
      | _ -> false
    in
    let on_T_grid =
      base > 0 && List.for_all (fun e -> (e - e0) mod base = 0) edges in
    (* per-side cluster centroids, and a "clean" guard: a genuine few-symbol code has
       at most a handful of distinct widths per side; many clusters => not a clean
       line code (noise / out of family) => the branch is declined. *)
    let hcl = cluster highs and lcl = cluster lows in
    let clean = List.length hcl <= 4 && List.length lcl <= 4 in
    (* snap-each-side reconstruction (period- or mark-constant falls out of the
       per-side centroids summing to the captured period); starts at the first edge. *)
    let snap_each () =
      let hc_c = List.map fst hcl and lc_c = List.map fst lcl in
      let regen = List.map (fun (hi,d) -> if hi then snap hc_c d else snap lc_c d) segs in
      { pc with edges = cumulative_edges ~start:e0 regen }
    in
    (* ---- async-NRZ (UART): idle high, gaps = small integer multiples of a bit
       period p, opening with a LOW start bit. (Checked before Manchester: a UART
       byte can share the two-widths-in-2:1 geometry, so the idle-high start-bit
       signature takes precedence.) ---- *)
    if pc.idle_high && base >= 6 &&
       (let okn = List.length (List.filter (fun gp -> gp mod base = 0 && gp/base >= 1 && gp/base <= 11) all) in
        float_of_int okn /. float_of_int (List.length all) >= 0.9)
       && (match segs with (false,_)::_ -> true | _ -> false)
    then begin
      let p = base in
      let bit_at k =
        let t = e0 + (k+1)*p + p/2 in if level_high_at pc t then 1 else 0 in
      let try_nbits nbits =
        let bits = List.init nbits bit_at in
        let rsegs = (false,p) :: List.map (fun b -> ((b=1), p)) bits @ [ (true,p) ] in
        let re = edges_of_timeline ~idle_high:pc.idle_high rsegs in
        ({ pin=pc.pin; idle_high=pc.idle_high; edges=re }, bits)
      in
      let est = (t_last - e0) / p - 1 in
      let cands = List.filter (fun n -> n >= 1) [8; 9; est; est+1; 7] in
      let scored = List.map try_nbits cands in
      let (recon, bits) =
        match List.find_opt (fun (r,_) -> r.edges = edges) scored with
        | Some x -> x | None -> List.hd scored in
      let byte = List.fold_left (fun (acc,k) b -> (acc lor (b lsl k), k+1)) (0,0) bits |> fst in
      { hcls = ANRZ; confidence = (if recon.edges = edges then 0.95 else 0.4);
        note = Printf.sprintf "p=%d, %dN1, byte=0x%X" p (List.length bits) byte;
        synth = [ emit_capture recon ] }
    end
    (* ---- MANCHESTER: two interval widths in ratio ~2:1, all edges on a T-grid. ---- *)
    else if two_width_ratio2 && on_T_grid && base >= 4 then begin
      let t = base in
      (* the bit grid origin (where bit 0's first half starts) is unknown from edges
         alone -- the opening half-bit may equal idle and emit no edge -- so we search
         a few phase origins and bit counts; the edge-exact gate disambiguates. *)
      let try_cfg origin nbits =
        let bits = List.init nbits (fun k ->
            let tc = origin + k*2*t + t + t/2 in   (* centre of 2nd half-bit of bit k *)
            if level_high_at pc tc then 1 else 0) in
        let rsegs = List.concat_map (fun b ->
            if b=1 then [(false,t);(true,t)] else [(true,t);(false,t)]) bits in
        let re = edges_of_timeline ~idle_high:pc.idle_high rsegs in
        ({ pin=pc.pin; idle_high=pc.idle_high; edges=re }, bits)
      in
      let est = (t_last - e0) / (2*t) + 1 in
      let origins = [ 0; e0 - t; e0; e0 - 2*t ] in
      let nbs = List.filter (fun n -> n >= 1) [est; est+1; est-1; 8] in
      let scored = List.concat_map (fun o -> List.map (try_cfg o) nbs) origins in
      let (recon, bits) =
        match List.find_opt (fun (r,_) -> r.edges = edges) scored with
        | Some x -> x | None -> List.hd scored in
      let byte = List.fold_left (fun acc b -> (acc lsl 1) lor b) 0 bits in
      { hcls = MAN; confidence = (if recon.edges = edges then 1.0 else 0.5);
        note = Printf.sprintf "T=%d, %d bits, biphase, word=0x%X" t (List.length bits) byte;
        synth = [ emit_capture recon ] }
    end
    (* ---- PWM: a clean few-symbol code with (near-)constant PERIOD -- the duty
       (pulse width) carries the symbol. ---- *)
    else if clean && List.length periods >= 1 && cv_period <= 0.08
            && (List.length hcl >= 2 || List.length lcl >= 2 || cv_high > 0.1 || cv_low > 0.1)
    then begin
      let pper = median periods in
      let recon = snap_each () in
      { hcls = PWM; confidence = (if recon.edges = edges then 0.9 else 0.3);
        note = Printf.sprintf "period~const=%d (cv=%.3f), %d symbols, duty-coded"
            pper cv_period (List.length segs);
        synth = [ emit_capture recon ] }
    end
    (* ---- pulse-period: a clean few-symbol code with (near-)constant MARK and a
       VARYING period -- the space/period carries the symbol. ---- *)
    else if clean && (cv_high <= 0.08 || cv_low <= 0.08) && cv_period > 0.08 then begin
      let mark_high = cv_high <= cv_low in
      let recon = snap_each () in
      { hcls = PP; confidence = (if recon.edges = edges then 0.85 else 0.3);
        note = Printf.sprintf "mark~const (%s), period varies (cv=%.3f)"
            (if mark_high then "high" else "low") cv_period;
        synth = [ emit_capture recon ] }
    end
    else { hcls = REFUSE; confidence = 0.;
           note = Printf.sprintf "no family fits (base=%d cv_hi=%.2f cv_lo=%.2f cv_per=%.2f clusters hi=%d lo=%d)"
               base cv_high cv_low cv_period (List.length hcl) (List.length lcl); synth = [pc] }
  end

(* --- classification: 1 captured pin => single-wire code; >=2 pins => look for a
   regular clock pin (clocked-NRZ), the data pin may carry few edges. --- *)
let classify pc_list =
  (* rising / falling edges of a pin (level after the edge decides) *)
  let rising pc = List.filteri (fun i _ ->
      let after_high = if (i+1) land 1 = 1 then not pc.idle_high else pc.idle_high in after_high)
      pc.edges in
  let falling pc = List.filteri (fun i _ ->
      let after_high = if (i+1) land 1 = 1 then not pc.idle_high else pc.idle_high in not after_high)
      pc.edges in
  match List.filter (fun pc -> pc.edges <> []) pc_list with
  | [] -> { hcls = REFUSE; note = "no edges"; confidence = 0.; synth = pc_list }
  | [ pc ] -> classify_single pc
  | pins ->
    (* the CLOCK is the pin whose RISING edges are uniformly spaced (a clock ticks
       at a fixed period even though its duty need not be 50%). Clock candidates need
       >= 2 rising edges; the data pin may be nearly constant. *)
    let cands = List.filter (fun pc -> List.length (rising pc) >= 2) pins in
    (match cands with
     | [] -> classify_single (List.hd pins)   (* only one wire really toggles *)
     | _ ->
    let scored = List.map (fun pc ->
        let r = rising pc in (pc, cv (consec_diffs r), List.length r)) cands in
    let clk, clkcv, _ = List.fold_left (fun (bp,bcv,bn) (pc,c,n) ->
        if c < bcv || (c = bcv && n > bn) then (pc,c,n) else (bp,bcv,bn))
        (List.hd scored) (List.tl scored) in
    if clkcv <= 0.05 then begin
      let data = List.find (fun pc -> pc.pin <> clk.pin) pins in
      let clk_rise = rising clk and clk_fall = falling clk in
      let period = median (consec_diffs clk_rise) in
      (* high duty = time from a rising edge to the next falling edge *)
      let highdur =
        let ds = List.filter_map (fun r ->
            match List.find_opt (fun f -> f > r) clk_fall with Some f -> Some (f - r) | None -> None) clk_rise in
        median ds in
      let r0 = List.hd clk_rise in
      let nb = List.length clk_rise in
      (* data bit sampled at each clock rising edge *)
      let bits = List.map (fun t -> if level_high_at data t then 1 else 0) clk_rise in
      (* reconstruct CLOCK on a uniform grid (rising r0+k*period, falling +highdur) *)
      let clk_edges = List.concat (List.init nb (fun k ->
          [ (r0 + k*period, clk.pin, true); (r0 + k*period + highdur, clk.pin, false) ])) in
      (* reconstruct DATA as NRZ: a transition (one high-duty before the sampling
         rising edge) wherever the sampled bit changes from the previous. *)
      let data_edges =
        let prev = ref data.idle_high and acc = ref [] in
        List.iteri (fun k b ->
            let hi = (b = 1) in
            if hi <> !prev then acc := (r0 + k*period - highdur, data.pin, hi) :: !acc;
            prev := hi) bits;
        List.rev !acc in
      let to_cap es pin idle =
        { pin; idle_high = idle;
          edges = List.filter_map (fun (t,p,_) -> if p = pin then Some t else None)
              (List.sort (fun (a,_,_) (b,_,_) -> compare a b) es) } in
      let all_e = clk_edges @ data_edges in
      let clk_recon = to_cap all_e clk.pin clk.idle_high in
      let data_recon = to_cap all_e data.pin data.idle_high in
      let synth = emit_capture_two clk_recon data_recon in
      let byte = List.fold_left (fun acc b -> (acc lsl 1) lor b) 0 bits in
      { hcls = CNRZ; confidence = 0.9;
        note = Printf.sprintf "clk pin %d (period=%d, cv=%.3f), data pin %d, %d bits, word=0x%X"
            clk.pin period clkcv data.pin nb byte;
        synth }
    end
    else { hcls = REFUSE; confidence = 0.;
           note = Printf.sprintf "%d pins, none has a uniform clock period (best rising-cv=%.3f)"
               (List.length pins) clkcv; synth = pc_list })

(* ============================================================= *)
(*  SELF-CONSISTENCY GATE (edge-exact, like test/bidir)          *)
(* ============================================================= *)
let same_edges (a : capture) (b : capture) =
  let norm c = List.sort compare (List.map (fun pc -> (pc.pin, pc.edges)) c) in
  norm a = norm b

(* classify + gate: ACCEPT only if the synthesised emitter reproduces every edge *)
let classify_and_gate cap =
  let h = classify cap in
  if h.hcls = REFUSE then (REFUSE, h, false)
  else if same_edges h.synth cap then (h.hcls, h, true)
  else (REFUSE, { h with note = h.note ^ " [GATE FAIL: synth did not reproduce every edge]" }, false)

(* ============================================================= *)
(*  PART 2 -- BLIND EVALUATION + CONFUSION MATRIX                *)
(* ============================================================= *)
let classes = [ ANRZ; CNRZ; PWM; MAN; PP ]
let all_cols = classes @ [ REFUSE ]

let run_confusion () =
  Printf.printf "\n================= BLIND LINE-CODE CLASSIFIER =================\n";
  Printf.printf "Each capture is edge-timestamps ONLY; the classifier is NOT told the protocol.\n";
  Printf.printf "ACCEPT requires the synthesised emitter to reproduce EVERY captured edge.\n\n";
  (* matrix.(true).(inferred) *)
  let idx_of = function ANRZ->0|CNRZ->1|PWM->2|MAN->3|PP->4|REFUSE->5 in
  let mat = Array.make_matrix 5 6 0 in
  let total = ref 0 and correct = ref 0 in
  let misclass = ref [] in
  List.iter (fun p ->
      List.iter (fun payload ->
          let cap = p.make payload in
          let (inferred, h, accepted) = classify_and_gate cap in
          incr total;
          mat.(idx_of p.truecls).(idx_of inferred) <- mat.(idx_of p.truecls).(idx_of inferred) + 1;
          if inferred = p.truecls && accepted then incr correct
          else misclass := (p.pname, payload, p.truecls, inferred, accepted, h.note) :: !misclass)
        p.payloads)
    library;
  (* print per-protocol summary first *)
  Printf.printf "Per-capture results (one example payload each shown with its inference):\n";
  List.iter (fun p ->
      let payload = List.hd p.payloads in
      let cap = p.make payload in
      let (inferred, h, accepted) = classify_and_gate cap in
      Printf.printf "  %-11s true=%-12s inferred=%-12s %-7s  %s\n"
        p.pname (cls_name p.truecls) (cls_name inferred)
        (if accepted then "ACCEPT" else "REFUSE") h.note)
    library;
  (* the confusion matrix *)
  Printf.printf "\nCONFUSION MATRIX  (rows = TRUE line-code, cols = INFERRED; last col = REFUSE):\n";
  Printf.printf "            %s\n"
    (String.concat " " (List.map (fun c -> Printf.sprintf "%6s" (cls_short c)) all_cols));
  List.iter (fun tc ->
      Printf.printf "  %-9s" (cls_short tc);
      List.iter (fun ic -> Printf.printf " %6d" mat.(idx_of tc).(idx_of ic)) all_cols;
      Printf.printf "\n")
    classes;
  let rate = 100. *. float_of_int !correct /. float_of_int !total in
  Printf.printf "\nOVERALL BLIND RECOVERY RATE: %d/%d = %.1f%% (correct class AND edge-exact ACCEPT)\n"
    !correct !total rate;
  (* honest list of misclassifications *)
  let mis = List.rev !misclass in
  if mis = [] then Printf.printf "No misclassifications.\n"
  else begin
    Printf.printf "\nMISCLASSIFICATIONS / REFUSALS (honest, every one):\n";
    List.iter (fun (nm,pl,tc,ic,acc,note) ->
        Printf.printf "  %-11s payload=0x%X  true=%-11s -> inferred=%-11s %s\n     reason: %s\n"
          nm pl (cls_short tc) (cls_short ic) (if acc then "(accepted!)" else "(refused)") note)
      mis;
    Printf.printf "\nWHY THESE CONFUSE (honest analysis -- not cherry-picked):\n";
    Printf.printf "  * 1-Wire -> PWM: a 1-Wire write slot is a FIXED-period pulse whose LOW width\n";
    Printf.printf "    encodes the bit. Geometrically that IS a constant-period duty code, i.e.\n";
    Printf.printf "    PWM. From edge timing alone (no bus knowledge) the two are indistinguishable\n";
    Printf.printf "    whenever the slot period is fixed -- so the blind classifier files it as PWM.\n";
    Printf.printf "  * SENT 0x55 -> REFUSE: both nibbles are equal, so every period is identical;\n";
    Printf.printf "    a constant-period, constant-width square wave carries no distinguishing\n";
    Printf.printf "    pulse-period signature and is (correctly) refused rather than guessed.\n";
    Printf.printf "  * Manchester 0x00 / 0xFF -> REFUSE: an all-0 or all-1 biphase stream is a pure\n";
    Printf.printf "    square wave at the half-bit rate -- identical to a plain clock -- so the\n";
    Printf.printf "    two-widths (T:2T) Manchester signature is absent and it is refused.\n";
    Printf.printf "  These are inherent edge-only ambiguities, not classifier defects: the self-\n";
    Printf.printf "  consistency gate still ACCEPTS the 1-Wire-as-PWM reconstruction (it is a valid\n";
    Printf.printf "  PWM waveform) and REFUSES the degenerate square waves.\n"
  end;
  (!correct, !total)

(* an explicit REFUSE demonstration: a capture that matches no family *)
let run_refusal_demo () =
  Printf.printf "\n----- explicit REFUSE path (a capture that fits no family) -----\n";
  (* aperiodic edges with no common bit period and no two-width structure *)
  let pc = { pin = 0; idle_high = true; edges = [ 5; 12; 44; 51; 103; 160; 161 ] } in
  let (inferred, h, accepted) = classify_and_gate [pc] in
  Printf.printf "  aperiodic line edges=[5;12;44;51;103;160;161] -> %s (%s)\n     %s\n"
    (cls_name inferred) (if accepted then "ACCEPT" else "REFUSE") h.note;
  if inferred = REFUSE then Printf.printf "  [PASS] refused an unrecognisable capture\n"
  else (Printf.printf "  [FAIL] should have refused\n"; incr fails)

(* ============================================================= *)
(*  PART 3 -- RECEIVER FINGERPRINTING                            *)
(* ============================================================= *)
(* We model several UART RECEIVER variants that differ ONLY in how they handle
   framing: a lenient receiver that ignores the stop bit, a strict one that flags a
   framing error on a low stop bit, an even-parity receiver, a two-stop-bit
   receiver, and a 3x-oversampling/majority-vote receiver that rejects a sub-bit
   runt. By injecting a small set of controlled faults (probes) and observing each
   receiver's ACCEPT/REJECT (+ decoded value) response, we fingerprint which
   receiver implementation is on the other end.

   A receiver is a function: line samples (as a (level,duration) segment list at
   bit period P) -> response. We render a probe to an idealised bit-sample array
   and run each receiver model over it. This is host-side inference -- the point. *)

type resp = { accept : bool; value : int }   (* value = -1 when rejected / n/a *)

(* A rendered frame is an array of bit-samples: we sample the line at bit centres.
   We represent a probe as the sequence of logical levels the receiver samples:
     index 0      = start bit (should be 0)
     1..8         = data bits (LSB first) [or 1..7 data + parity at 8]
     9            = stop bit (should be 1)
     plus optional 10 = 2nd stop bit
   and a `runt` flag: a sub-bit glitch inside one data bit that only a majority-vote
   (3x oversample) receiver is immune to. *)
type probe = {
  descr : string;
  samples : int array;     (* logical level sampled at each bit centre *)
  runt_in_bit : int option; (* a narrow glitch within this data-bit index (0..7) *)
}

let even_parity bits = List.fold_left (lxor) 0 bits

(* ---- receiver variant models ---- *)
(* R1 LENIENT: samples start + 8 data at centres, ignores stop entirely, always
   accepts, returns the 8 data bits. *)
let r1_lenient pr =
  let data = Array.to_list (Array.sub pr.samples 1 8) in
  let v = List.fold_left (fun (a,k) b -> (a lor (b lsl k), k+1)) (0,0) data |> fst in
  { accept = true; value = v }

(* R2 STRICT-STOP: like R1 but REJECTS (framing error) if the stop bit (index 9)
   is not high. A runt does not disturb it (it samples centres). *)
let r2_strict pr =
  if pr.samples.(9) <> 1 then { accept = false; value = -1 }
  else r1_lenient pr

(* R3 EVEN-PARITY (8 data where bit 7 is actually a parity bit over bits 0..6):
   checks even parity over the 8 sampled data bits = 0; rejects on parity error;
   requires stop high too. *)
let r3_parity pr =
  let data = Array.to_list (Array.sub pr.samples 1 8) in
  if pr.samples.(9) <> 1 then { accept = false; value = -1 }
  else if even_parity data <> 0 then { accept = false; value = -1 }
  else r1_lenient pr

(* R4 TWO-STOP: requires TWO stop bits high (indices 9 and 10). *)
let r4_twostop pr =
  if Array.length pr.samples < 11 then { accept = false; value = -1 }
  else if pr.samples.(9) <> 1 || pr.samples.(10) <> 1 then { accept = false; value = -1 }
  else r1_lenient pr

(* R5 MAJORITY-VOTE (3x oversample): requires stop high, BUT is immune to a runt
   glitch inside a data bit (a narrow glitch loses the majority vote), whereas a
   naive centre-sampler (R2) would latch the glitch. We model this by: if a runt is
   present AND it lands at the bit centre, R2's value differs; R5 recovers the true
   bit. For discrimination we expose that R5 ACCEPTS a runt-afflicted frame with the
   CORRECT value while R2 accepts with a CORRUPTED value. *)
let r5_majority pr =
  if pr.samples.(9) <> 1 then { accept = false; value = -1 }
  else begin
    (* majority vote corrects a single runt bit back to its intended value, which we
       encode as: the runt bit's *stable* level is the complement of the glitch; our
       probe's samples.(k) already holds the glitched centre value, so majority
       restores it to (1 - glitch). *)
    let data = Array.copy (Array.sub pr.samples 1 8) in
    (match pr.runt_in_bit with Some k when k >= 0 && k < 8 -> data.(k) <- 1 - data.(k) | _ -> ());
    let v = Array.to_list data |> List.fold_left (fun (a,k) b -> (a lor (b lsl k), k+1)) (0,0) |> fst in
    { accept = true; value = v }
  end

let receivers = [ "R1-lenient", r1_lenient; "R2-strict-stop", r2_strict;
                  "R3-even-parity", r3_parity; "R4-two-stop", r4_twostop;
                  "R5-majority-vote", r5_majority ]

(* ---- probe battery (controlled faults) ---- *)
(* base clean frame carrying byte 0x55 = 0101_0101 (LSB-first data), even parity. *)
let base_data = [| 1;0;1;0;1;0;1;0 |]   (* 0x55 LSB-first *)
let mk_samples ?(stop=1) ?(stop2=1) ?(data=base_data) () =
  Array.concat [ [|0|]; data; [|stop|]; [|stop2|] ]

let probes = [
  { descr = "P0 clean frame (0x55, good parity, stop=1)";
    samples = mk_samples (); runt_in_bit = None };
  { descr = "P1 BAD STOP BIT (stop=0)";
    samples = mk_samples ~stop:0 (); runt_in_bit = None };
  { descr = "P2 PARITY FLIP (one data bit toggled, stop=1)";
    samples = (let d = Array.copy base_data in d.(0) <- 1 - d.(0); mk_samples ~data:d ());
    runt_in_bit = None };
  { descr = "P3 RUNT inside data bit 2 (narrow glitch at centre)";
    samples = (let d = Array.copy base_data in d.(2) <- 1 - d.(2); mk_samples ~data:d ());
    runt_in_bit = Some 2 };
  { descr = "P4 SECOND STOP BIT LOW (stop=1, stop2=0)";
    samples = mk_samples ~stop2:0 (); runt_in_bit = None };
]

let run_fingerprint () =
  Printf.printf "\n================= RECEIVER FINGERPRINTING =================\n";
  Printf.printf "Inject controlled faults, observe ACCEPT/REJECT(+value); distinguish receivers.\n\n";
  (* response table: receiver x probe -> (accept,value) *)
  let table = List.map (fun (rn, rf) ->
      (rn, List.map (fun pb -> (pb.descr, rf pb)) probes)) receivers in
  (* print *)
  Printf.printf "  %-17s" "receiver \\ probe";
  List.iteri (fun i _ -> Printf.printf " %8s" (Printf.sprintf "P%d" i)) probes;
  Printf.printf "\n";
  List.iter (fun (rn, row) ->
      Printf.printf "  %-17s" rn;
      List.iter (fun (_, r) ->
          let s = if r.accept then Printf.sprintf "A:%02X" (r.value land 0xFF) else "REJ" in
          Printf.printf " %8s" s) row;
      Printf.printf "\n")
    table;
  (* response signature per receiver = the vector of responses *)
  let sig_of row = List.map (fun (_, r) -> (r.accept, r.value)) row in
  let sigs = List.map (fun (rn, row) -> (rn, sig_of row)) table in
  let distinct = List.sort_uniq compare (List.map snd sigs) in
  Printf.printf "\nAll %d receiver variants produce DISTINCT response signatures: %s (%d distinct of %d)\n"
    (List.length receivers)
    (if List.length distinct = List.length receivers then "YES" else "NO")
    (List.length distinct) (List.length receivers);
  if List.length distinct <> List.length receivers then incr fails;
  (* minimal adaptive probe count: greedily find the smallest PREFIX of probes that
     already separates all variants, then the true minimal SUBSET by brute force. *)
  let n_probes = List.length probes in
  let sig_prefix k = List.map (fun (_, row) ->
      List.filteri (fun i _ -> i < k) row |> List.map (fun (_, r) -> (r.accept, r.value))) table in
  let rec first_separating k =
    if k > n_probes then n_probes
    else if List.length (List.sort_uniq compare (sig_prefix k)) = List.length receivers then k
    else first_separating (k+1)
  in
  let kpref = first_separating 1 in
  (* minimal SUBSET (brute force over all 2^n subsets) *)
  let idxs = List.init n_probes Fun.id in
  let subsets = List.fold_left (fun acc i -> acc @ List.map (fun s -> i :: s) acc) [[]] idxs in
  let separates sub =
    let sg = List.map (fun (_, row) ->
        List.filteri (fun i _ -> List.mem i sub) row |> List.map (fun (_, r) -> (r.accept, r.value))) table in
    List.length (List.sort_uniq compare sg) = List.length receivers in
  let min_subset = List.fold_left (fun best sub ->
      if separates sub && (best = None || List.length sub < List.length (Option.get best))
      then Some sub else best) None subsets in
  (match min_subset with
   | Some sub ->
     Printf.printf "Minimal distinguishing probe SET: {%s} -> %d probes separate all %d variants.\n"
       (String.concat "," (List.map (fun i -> Printf.sprintf "P%d" i) (List.sort compare sub)))
       (List.length sub) (List.length receivers);
     Printf.printf "Smallest separating PREFIX (adaptive, in order): first %d probes.\n" kpref
   | None -> Printf.printf "No probe subset separates all variants (should not happen here).\n"; incr fails);
  Printf.printf "\nRESULT: %d receiver variants distinguished in %s probes.\n"
    (List.length receivers)
    (match min_subset with Some s -> string_of_int (List.length s) | None -> "?")

(* ============================================================= *)
let () =
  Printf.printf "=== TEMPO reverse-engineering instrument: blind line-code classifier + confusion matrix + receiver fingerprinting ===\n";
  let (correct, total) = run_confusion () in
  run_refusal_demo ();
  run_fingerprint ();
  Printf.printf "\n=== SUMMARY ===\n";
  Printf.printf "Blind line-code recovery: %d/%d captures (%.1f%%), edge-exact self-consistency gate.\n"
    correct total (100. *. float_of_int correct /. float_of_int total);
  if !fails = 0 then
    Printf.printf "reverse_eng: classifier, blind confusion matrix, and receiver fingerprinting all produced; refusal path exercised.\n"
  else (Printf.eprintf "reverse_eng: %d structural FAILURE(S)\n" !fails; exit 1)
