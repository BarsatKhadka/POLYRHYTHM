(* wavedrom.ml -- B7 (emitter side): compile a WaveDrom-style timing diagram
   into PE-Chip emitter firmware (an [Isa.t array]) with NO hand-written
   assembly, then verify the compiled firmware reproduces the drawn waveform
   sample-for-sample on the golden-model emulator.

   The flow mirrors methodology.md Layer 0->4: the diagram is the spec; the
   compiler residualizes it onto the one ISA (isa.ml); Emu.run (emu.ml) replays
   it; [level_at] at each time unit is the oracle. A diagram "round-trips" when
   the emulated waveform equals the drawn waveform at every cared-about unit.

   WaveDrom lane = { name; pin; wave } where [wave] is a per-unit string of
   symbols: '0'/'1' drive low/high, 'z' hi-Z, '.' hold previous, 'x' don't-care.
   Each character is one time unit = [unit] ticks (the tick-per-unit mapping).

   Compilation strategy -- walk the merged diagram left-to-right:
     * a transition on a lane at unit k becomes an edge at absolute time k*unit;
     * edges that land on the SAME time unit (simultaneous edges) are emitted at
       the SAME cursor, atomically, via the A2 SETM masked write (plus a SETM
       Release for any pins going hi-Z at that instant);
     * runs of '.' (and runs of an unchanged level) coalesce into the [delay]
       carried to the next edge -- "timing is data";
     * a lone edge uses a plain [set ~pin ~delay value] (which both emits and
       advances time); a simultaneous group uses SETM(s) and then advances the
       cursor with the one clean non-driving time step, [load delta; sample
       ~mask:0] (SAMPLE captures nothing but walks [now] forward by [delta]). *)

type sym = S0 | S1 | Sz | Shold | Sx

let sym_of_char = function
  | '0' -> S0 | '1' -> S1
  | 'z' | 'Z' -> Sz
  | '.' -> Shold
  | 'x' | 'X' -> Sx
  | c -> invalid_arg (Printf.sprintf "wavedrom: unsupported wave symbol %C" c)

(* a signal lane: a display name, the physical pin it maps to, its wave string. *)
type lane = { name : string; pin : int; wave : string }

(* a diagram: the tick-per-unit mapping and the named lanes. *)
type diagram = { unit : int; lanes : lane list }

(* resolve a wave string into per-unit (driven value, care?) arrays.
   '.'/'x' hold the previous resolved value; 'x' additionally clears [care] so
   the verifier does not assert a don't-care unit. A wave may not start with '.'. *)
let resolve (wave : string) : Isa.value array * bool array =
  let n = String.length wave in
  let drive = Array.make n Isa.Low in
  let care = Array.make n true in
  for k = 0 to n - 1 do
    (match sym_of_char wave.[k] with
     | S0 -> drive.(k) <- Isa.Low
     | S1 -> drive.(k) <- Isa.High
     | Sz -> drive.(k) <- Isa.HiZ
     | Shold ->
       if k = 0 then invalid_arg "wavedrom: a wave may not start with '.'";
       drive.(k) <- drive.(k - 1);
       care.(k) <- care.(k - 1)
     | Sx ->
       drive.(k) <- (if k = 0 then Isa.Low else drive.(k - 1));
       care.(k) <- false)
  done;
  (drive, care)

(* the compiler: diagram -> a single interleaved program driving all lanes. *)
let wave_to_firmware (d : diagram) : Isa.t array =
  let unit = d.unit in
  (* 1. gather every lane transition as (abs_time, pin, value). *)
  let trans =
    List.concat_map
      (fun lane ->
         let drive, _care = resolve lane.wave in
         let acc = ref [] in
         Array.iteri
           (fun k v ->
              if k = 0 || v <> drive.(k - 1) then
                acc := (k * unit, lane.pin, v) :: !acc)
           drive;
         List.rev !acc)
      d.lanes
  in
  (* 2. group simultaneous edges by absolute time (Map keeps times sorted). *)
  let module M = Map.Make (Int) in
  let groups =
    List.fold_left
      (fun m (t, pin, v) ->
         let cur = try M.find t m with Not_found -> [] in
         M.add t ((pin, v) :: cur) m)
      M.empty trans
  in
  let times = List.map fst (M.bindings groups) in
  (* 3. emit, advancing the global cursor by [delta] between successive groups. *)
  let prog = ref [] in
  let push i = prog := i :: !prog in
  let open Isa in
  let rec walk = function
    | [] -> ()
    | t :: rest ->
      let delta = match rest with t2 :: _ -> t2 - t | [] -> 0 in
      let pins = M.find t groups in
      (match pins with
       | [ (pin, v) ] ->
         (* lone edge: SET both emits at the cursor and carries the delay. *)
         push (set ~pin ~delay:delta v)
       | _ ->
         (* simultaneous edges -> atomic A2 SETM write(s) at one cursor. *)
         let driven = List.filter (fun (_, v) -> v <> HiZ) pins in
         let hiz = List.filter (fun (_, v) -> v = HiZ) pins in
         if driven <> [] then begin
           let valbits =
             List.fold_left
               (fun acc (p, v) -> if v = High then acc lor (1 lsl p) else acc)
               0 driven
           in
           let mask =
             List.fold_left (fun acc (p, _) -> acc lor (1 lsl p)) 0 driven
           in
           push (load valbits);
           push (setm ~mask ~mode:Drive ())
         end;
         if hiz <> [] then begin
           let mask =
             List.fold_left (fun acc (p, _) -> acc lor (1 lsl p)) 0 hiz
           in
           push (setm ~mask ~mode:Release ())
         end;
         (* SETM is zero-delay: walk the cursor forward with a clean SAMPLE. *)
         if delta > 0 then begin
           push (load delta);
           push (sample ~mask:0 ())
         end);
      walk rest
  in
  walk times;
  Array.of_list (List.rev !prog)

(* ============================ B7 recognizer side ============================

   The emitter compiler above turns a drawn diagram INTO firmware that produces
   the waveform. The recognizer compiler turns the SAME diagram into firmware
   that READS a waveform back and recovers the drawn data -- no hand-written
   assembly either way. This closes the emit o recognize loop: feed the
   emitter's own waveform to the recognizer and get the drawn bits/edges out.

   Two lane disciplines, honestly scoped:

   * CLOCKED (a named clock lane): the recognizer is a WAITPIN on the clock lane
     plus a SAMPLE of the data lane(s) at each active clock edge. For each edge
     of the clock wave it emits
         WAITPIN clk <pre>   (* ensure the clock is on the inactive level *)
         WAITPIN clk <act>   (* ride the active edge: now := edge time *)
         LOAD 0; SAMPLE mask (* capture the data pins at that instant *)
     so the captures stream is exactly the data bit sampled per clock edge --
     the A3 SAMPLE path. Handles 1+ data lanes (one SAMPLE captures all).

   * SELF-TIMED (no clock): the recognizer TSTAMPs each edge of the lane in the
     order drawn, advancing [now] onto each found edge with a WAITPIN so the
     next TSTAMP (which finds the next edge strictly after [now]) steps forward.
     The captures stream is the sequence of edge times. Single-lane only; see
     the honesty note in the test for multi-lane self-timed. *)

(* treat Lz as "high" exactly as Emu.is_high does, so edge detection here agrees
   with how the emulator reads a line back through [input]. *)
let sym_is_high = function Isa.High | Isa.HiZ -> true | Isa.Low -> false

(* the units (wave indices) at which [wave] has a rising / falling edge. *)
let edge_units ~(rising : bool) (wave : string) =
  let drive, _ = resolve wave in
  let acc = ref [] in
  for k = 1 to Array.length drive - 1 do
    let cur = sym_is_high drive.(k) and prev = sym_is_high drive.(k - 1) in
    let edge = if rising then cur && not prev else prev && not cur in
    if edge then acc := k :: !acc
  done;
  List.rev !acc

(* all edges of [wave] in time order, each tagged with its polarity (rising?). *)
let edges_in_order (wave : string) =
  let drive, _ = resolve wave in
  let acc = ref [] in
  for k = 1 to Array.length drive - 1 do
    let cur = sym_is_high drive.(k) and prev = sym_is_high drive.(k - 1) in
    if cur <> prev then acc := (k, cur (* rising? *)) :: !acc
  done;
  List.rev !acc

(* default clock detection: a lane whose name looks like a clock. *)
let looks_like_clock name =
  let s = String.lowercase_ascii name in
  let contains sub =
    let n = String.length s and m = String.length sub in
    let rec go i = i + m <= n && (String.sub s i m = sub || go (i + 1)) in
    m <= n && go 0
  in
  contains "clk" || contains "scl" || contains "sck"

(* the recognizer compiler: diagram -> recognizer firmware (Isa.t array).
   [clock] names the clock lane (else detected by name; else self-timed).
   [data] names the data lanes to sample (else: every non-clock lane).
   [active] is the clock edge data is sampled on (default rising). *)
let wave_to_recognizer ?clock ?(active = Isa.Rising) ?data (d : diagram) :
    Isa.t array =
  let find name =
    match List.find_opt (fun l -> l.name = name) d.lanes with
    | Some l -> l
    | None -> invalid_arg (Printf.sprintf "wavedrom: no lane named %S" name)
  in
  let clock_lane =
    match clock with
    | Some n -> Some (find n)
    | None -> List.find_opt (fun l -> looks_like_clock l.name) d.lanes
  in
  let prog = ref [] in
  let push i = prog := i :: !prog in
  let open Isa in
  (match clock_lane with
   | Some clk ->
     (* --- clocked recognizer: WAITPIN on the clock, SAMPLE the data --- *)
     let data_lanes =
       match data with
       | Some names -> List.map find names
       | None -> List.filter (fun (l : lane) -> l.name <> clk.name) d.lanes
     in
     let data_mask =
       List.fold_left (fun a (l : lane) -> a lor (1 lsl l.pin)) 0 data_lanes
     in
     let rising = active = Isa.Rising in
     let pre = if rising then 0 else 1 and act = if rising then 1 else 0 in
     let n_edges = List.length (edge_units ~rising clk.wave) in
     for _ = 1 to n_edges do
       push (waitpin ~pin:clk.pin ~level:pre);
       push (waitpin ~pin:clk.pin ~level:act);
       push (load 0);
       push (sample ~mask:data_mask ())
     done
   | None ->
     (* --- self-timed recognizer: TSTAMP every edge, in order, of each lane.
        One lane at a time (captures are grouped per lane). --- *)
     List.iter
       (fun (lane : lane) ->
          List.iter
            (fun (_k, rising) ->
               push (tstamp ~pin:lane.pin
                       ~edge:(if rising then Rising else Falling) ());
               push (waitpin ~pin:lane.pin ~level:(if rising then 1 else 0)))
            (edges_in_order lane.wave))
       d.lanes);
  Array.of_list (List.rev !prog)

let value_to_lvl = function
  | Isa.Low -> Emu.L0
  | Isa.High -> Emu.L1
  | Isa.HiZ -> Emu.Lz

(* mismatches: per (lane, unit) where the emulated level differs from the drawn
   level (don't-care units excluded). An empty list == a perfect round-trip. *)
let mismatches ?(idle = Emu.L0) (d : diagram) (events : Emu.event list) =
  List.concat_map
    (fun lane ->
       let drive, care = resolve lane.wave in
       let acc = ref [] in
       for k = 0 to Array.length drive - 1 do
         if care.(k) then begin
           let t = k * d.unit in
           let got = Emu.level_at events ~idle ~pin:lane.pin ~t in
           let want = value_to_lvl drive.(k) in
           if got <> want then acc := (lane.name, k) :: !acc
         end
       done;
       List.rev !acc)
    d.lanes

(* verify: compile, run on the golden model, and check sample-for-sample. *)
let verify ?(idle = Emu.L0) (d : diagram) =
  let prog = wave_to_firmware d in
  let events = (Emu.run prog).Emu.events in
  let miss = mismatches ~idle d events in
  (miss = [], prog, events, miss)

(* does the program use the A2 atomic SETM write (for simultaneous edges)? *)
let count_setm (prog : Isa.t array) =
  Array.fold_left
    (fun a (i : Isa.t) ->
       if i.Isa.op = Isa.SETM && Isa.setm_kind i = Isa.Output then a + 1 else a)
    0 prog
