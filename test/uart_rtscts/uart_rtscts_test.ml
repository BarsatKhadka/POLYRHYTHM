(* uart_rtscts_test.ml -- C1 remaining: UART hardware flow control (RTS/CTS).

   This closes the last UART feature clause: hardware flow control. We model, on
   the frozen appointment-ISA + the golden emulator, the two halves of an RTS/CTS
   handshake and check them with independent oracles:

   TRANSMITTER (firmware built only from the frozen verbs): before every frame the
   TX firmware GATES on a CTS input pin. CTS asserted (high) = clear to send; CTS
   deasserted (low) = the far end's receive buffer is near full, pause. The gate is
   a WAITPIN on the CTS pin -- the one verb that advances the time base while its
   condition is false, so the transmitter genuinely *waits* (stalls the timeline)
   until CTS re-asserts, rather than busy-looping. (BRPIN, a zero-time conditional,
   is used for a one-shot "is CTS asserted right now?" status read -- see part 3 --
   because a BRPIN spin cannot wait: it never advances [now], so the input could
   never change. That is a real model fact and is called out honestly below.)

   RECEIVER (a standalone buffer model): a FIFO of finite capacity fills as frames
   arrive and drains one frame every `drain` ticks. It asserts RTS (-> the TX's CTS
   goes low) when occupancy reaches a high-watermark (near full) and releases it
   under a low-watermark (hysteresis). We prove: (a) RTS asserts exactly at the
   near-full boundary; (b) when the TX honours RTS the buffer NEVER overflows; and
   (c) the SAME arrival rate WITHOUT flow control WOULD overflow -- so the handshake
   is doing real work, not decorating a case that never fills.

   INDEPENDENT ORACLE (shares no code with the firmware): reads the emitted TX pin
   waveform, finds every frame (start = falling edge from idle high), decodes it
   8N1 LSB-first, and -- the flow-control assertion -- confirms NO frame start edge
   ever lands inside a CTS-deasserted window, while every payload still round-trips
   and the gated frames resume right after CTS re-asserts.

   Honesty boundary: this is the EMULATOR-level model. The TX gate is the frozen
   WAITPIN verb (same primitive the RTL sequencer implements for clock-stretch in
   test/i2c_stress), so the transmitter half ports directly to RTL. The receiver
   buffer / RTS generation is a behavioural model (a FIFO + watermarks); a real
   chip would implement RTS from the A4 RX-FIFO occupancy (q_hiwater-style
   telemetry already exists in src/pe_soc.v) -- that wiring is RTL, not modelled
   here. *)

open Isa

let fails = ref 0
let check name c = Printf.printf "  [%s] %s\n" (if c then "PASS" else "FAIL") name; if not c then incr fails

let tx = 0            (* UART TX line *)
let cts = 1           (* CTS input pin: high = clear to send *)
let bp = 16           (* bit period *)
let frame_bits = 10   (* 8N1: start + 8 data + stop *)
let frame_len = frame_bits * bp

(* ---- TRANSMITTER firmware (frozen ISA only) ----
   idle-high lead-in, then for each byte: WAITPIN(cts=1) to honour flow control,
   LOAD the byte, SET start(0), SHIFT 8 data bits LSB-first, SET stop(1). *)
let uart_tx_fc bytes =
  let frame v =
    [ waitpin ~pin:cts ~level:1 ]                       (* gate: wait for clear-to-send *)
    @ [ load v; set ~pin:tx ~delay:bp Low ]             (* start bit *)
    @ List.init 8 (fun _ -> shift ~pin:tx ~delay:bp ()) (* data bits, LSB-first *)
    @ [ set ~pin:tx ~delay:bp High ]                    (* stop bit / return to idle *)
  in
  Array.of_list
    ([ set_cfg ~reg:Emu.cfg_shiftdir 0
     ; set_cfg ~reg:Emu.cfg_shiftwidth 8
     ; set ~pin:tx ~delay:bp High ]                     (* idle-high lead-in *)
     @ List.concat_map frame bytes)

(* WAITPIN time of frame i assuming no stall: lead-in (bp) + i whole frames. *)
let wait_now i = bp + i * frame_len

(* ---- INDEPENDENT UART oracle (reads only the emitted waveform) ---- *)
let falling events ~pin =
  let evs = List.filter (fun (e : Emu.event) -> e.pin = pin) events in
  let acc = ref [] and prev = ref Emu.L1 in
  List.iter (fun (e : Emu.event) ->
      if Emu.is_high !prev && not (Emu.is_high e.v) then acc := e.Emu.t :: !acc; prev := e.Emu.v) evs;
  List.rev !acc

let bit_high events ~t = Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:tx ~t)

(* decode every 8N1 frame; returns (start_time, value) list in order *)
let decode_all events =
  let starts = Array.of_list (falling events ~pin:tx) in
  let n = Array.length starts in
  let out = ref [] and i = ref 0 in
  while !i < n do
    let t0 = starts.(!i) in
    let v = ref 0 in
    for k = 0 to 7 do
      if bit_high events ~t:(t0 + bp * (k + 1) + bp / 2) then v := !v lor (1 lsl k)
    done;
    out := (t0, !v) :: !out;
    let frame_end = t0 + frame_len in
    incr i;
    while !i < n && starts.(!i) < frame_end do incr i done
  done;
  List.rev !out

(* a CTS stimulus with a set of deasserted (low) windows; high (clear) elsewhere *)
let cts_input windows pin t =
  if pin <> cts then true
  else not (List.exists (fun (lo, hi) -> t >= lo && t < hi) windows)

let in_any_window windows t = List.exists (fun (lo, hi) -> t >= lo && t < hi) windows

(* ============================ RECEIVER buffer model ============================ *)
(* A finite FIFO: frames arrive at the given times, drain one every [drain] ticks.
   RTS deasserts the TX CTS when occupancy >= hi_wm, re-asserts under lo_wm.
   Returns (max_occupancy, overflowed, rts_windows) where rts_windows are the
   [lo,hi) intervals during which RTS is asserted (CTS held low). [honour]=true
   models a TX that pauses while RTS is asserted (no arrival during those windows).*)
let receiver_model ~capacity ~hi_wm ~lo_wm ~drain ~honour arrivals =
  let occ = ref 0 and maxocc = ref 0 and overflow = ref false in
  let rts = ref false and windows = ref [] and win_start = ref 0 in
  let next_drain = ref drain in
  let tmax = (List.fold_left max 0 arrivals) + capacity * drain + 10 in
  let arr = List.sort compare arrivals in
  let pending = ref arr in
  for t = 0 to tmax do
    (* drain *)
    if t = !next_drain then begin
      if !occ > 0 then decr occ;
      next_drain := !next_drain + drain
    end;
    (* arrivals at t: a frame is accepted unless (honouring RTS) RTS is asserted *)
    while !pending <> [] && List.hd !pending = t do
      pending := List.tl !pending;
      if honour && !rts then ()            (* TX paused: frame not sent, no arrival *)
      else begin
        incr occ;
        if !occ > capacity then overflow := true
      end
    done;
    if !occ > !maxocc then maxocc := !occ;
    (* RTS hysteresis *)
    if (not !rts) && !occ >= hi_wm then (rts := true; win_start := t)
    else if !rts && !occ <= lo_wm then (rts := false; windows := (!win_start, t) :: !windows)
  done;
  if !rts then windows := (!win_start, tmax + 1) :: !windows;
  (!maxocc, !overflow, List.rev !windows)

(* ============================================================================= *)
let () =
  Random.init 0xC75;
  Printf.printf "=== UART RTS/CTS flow control (C1 remaining) ===\n";

  (* ---------- 1. Baseline: CTS always asserted -> every frame transmits ---------- *)
  let payloads = [ 0x55; 0xA3; 0x00; 0xFF; 0x3C ] in
  let baseline = decode_all (Emu.run ~input:(cts_input []) (uart_tx_fc payloads)).Emu.events in
  check (Printf.sprintf "baseline (CTS high): all %d frames transmit and round-trip" (List.length payloads))
    (List.map snd baseline = payloads);
  let baseline_starts = List.map fst baseline in

  (* ---------- 2. Flow control gates a frame: no start edge inside the window ---------- *)
  (* deassert CTS around frame 2's gate; it must stall until the window ends. *)
  let gate_i = 2 in
  let w_lo = wait_now gate_i - 4 and w_hi = wait_now gate_i + 120 in
  let windows = [ (w_lo, w_hi) ] in
  let ev = (Emu.run ~input:(cts_input windows) (uart_tx_fc payloads)).Emu.events in
  let decoded = decode_all ev in
  check "flow control: all payloads still round-trip under a CTS-deassert window"
    (List.map snd decoded = payloads);
  (* ORACLE: no frame START (falling) edge may land inside a deasserted window *)
  let starts = falling ev ~pin:tx in
  let no_send_in_window = not (List.exists (in_any_window windows) starts) in
  check "ORACLE: no frame start edge occurs while CTS is deasserted" no_send_in_window;
  (* resume: the gated frame now starts at/after the window end, and strictly later
     than its baseline start (handshake actually delayed it) *)
  let gated_start = fst (List.nth decoded gate_i) in
  let gated_base = List.nth baseline_starts gate_i in
  check (Printf.sprintf "resume: gated frame %d start %d >= window end %d (baseline was %d, delayed)"
           gate_i gated_start w_hi gated_base)
    (gated_start >= w_hi && gated_start > gated_base);
  (* frames before the gate are UNaffected (same start times as baseline) *)
  let pre_ok = ref true in
  List.iteri (fun i (t, _) -> if i < gate_i && t <> List.nth baseline_starts i then pre_ok := false) decoded;
  check "pre-gate frames are unaffected (identical start times to baseline)" !pre_ok;

  (* ---------- 3. BRPIN one-shot CTS status read (zero-time conditional) ---------- *)
  (* A short program that records, on two status pins, whether CTS is asserted at a
     fixed instant -- showing BRPIN reads the CTS pin. (It cannot WAIT: BRPIN never
     advances the timeline, so waiting is WAITPIN's job -- asserted above.) *)
  let ok_pin = 6 and busy_pin = 7 in
  let poll =
    [| set ~pin:ok_pin ~delay:0 Low            (* 0 *)
     ; set ~pin:busy_pin ~delay:0 Low          (* 1 *)
     ; set ~pin:tx ~delay:bp High              (* 2: advance now to bp *)
     ; brpin ~pin:cts ~level:1 ~target:5       (* 3: CTS high? -> clear path *)
     ; brpin ~pin:cts ~level:0 ~target:7       (* 4: else busy path (unconditional here) *)
     ; set ~pin:ok_pin ~delay:0 High           (* 5: clear-to-send recorded *)
     ; brpin ~pin:ok_pin ~level:1 ~target:8    (* 6: jump past busy block *)
     ; set ~pin:busy_pin ~delay:0 High |]      (* 7: busy recorded *)
  in
  let lvl events pin = Emu.is_high (Emu.level_at events ~idle:Emu.L0 ~pin ~t:1_000_000) in
  let ev_clear = (Emu.run ~input:(cts_input []) poll).Emu.events in
  let ev_busy = (Emu.run ~input:(cts_input [ (0, 1_000) ]) poll).Emu.events in
  check "BRPIN status read: CTS asserted -> OK pin set, BUSY clear"
    (lvl ev_clear ok_pin && not (lvl ev_clear busy_pin));
  check "BRPIN status read: CTS deasserted -> BUSY pin set, OK clear"
    (lvl ev_busy busy_pin && not (lvl ev_busy ok_pin));

  (* ---------- 4. RECEIVER RTS model: near-full assert, no overflow, work done ---------- *)
  (* Frames arrive back-to-back (every frame_len ticks) faster than they drain. *)
  let capacity = 4 and hi_wm = 3 and lo_wm = 1 and drain = frame_len * 3 in
  let n_arr = 12 in
  let arrivals = List.init n_arr (fun i -> i * frame_len) in
  (* (a) WITHOUT flow control the buffer overflows at this arrival rate *)
  let max_no, ovf_no, _ =
    receiver_model ~capacity ~hi_wm ~lo_wm ~drain ~honour:false arrivals in
  check (Printf.sprintf "receiver WITHOUT flow control overflows (max occ %d > cap %d)" max_no capacity)
    (ovf_no && max_no > capacity);
  (* (b) WITH the TX honouring RTS the buffer stays within capacity -- no overflow *)
  let max_fc, ovf_fc, rts_windows =
    receiver_model ~capacity ~hi_wm ~lo_wm ~drain ~honour:true arrivals in
  check (Printf.sprintf "receiver WITH flow control never overflows (max occ %d <= cap %d)" max_fc capacity)
    ((not ovf_fc) && max_fc <= capacity);
  (* (c) RTS actually asserted (near-full reached) -- the handshake engaged *)
  check (Printf.sprintf "receiver asserts RTS when near full (%d assert-window(s))" (List.length rts_windows))
    (rts_windows <> [] && max_fc >= hi_wm);

  (* ---------- 5. Closed loop: feed the receiver's RTS windows to the TX as CTS ---------- *)
  (* The RTS-asserted intervals become CTS-deassert windows; the emulator TX must
     not launch a frame inside any of them, tying parts 2 and 4 together. *)
  let many = List.init 8 (fun i -> (i * 37 + 0x11) land 0xFF) in
  let ev5 = (Emu.run ~input:(cts_input rts_windows) (uart_tx_fc many)).Emu.events in
  let dec5 = decode_all ev5 in
  let starts5 = falling ev5 ~pin:tx in
  check "closed loop: TX honours receiver RTS -> no frame start inside any RTS window"
    (not (List.exists (in_any_window rts_windows) starts5));
  check "closed loop: every payload still round-trips through the gated transmitter"
    (List.map snd dec5 = many);

  (* ---------- 6. Fuzz: random payloads + a random gating window ---------- *)
  let fuzz_n = 2000 in
  let fuzz_ok = ref 0 in
  for _ = 1 to fuzz_n do
    let nb = 3 + Random.int 4 in
    let ps = List.init nb (fun _ -> Random.int 256) in
    let gi = 1 + Random.int (nb - 1) in                 (* gate some interior frame *)
    let lo = wait_now gi - Random.int 4 in
    let hi = wait_now gi + 1 + Random.int 200 in
    let win = [ (lo, hi) ] in
    let e = (Emu.run ~input:(cts_input win) (uart_tx_fc ps)).Emu.events in
    let d = decode_all e in
    let st = falling e ~pin:tx in
    if List.map snd d = ps && not (List.exists (in_any_window win) st) then incr fuzz_ok
  done;
  check (Printf.sprintf "fuzz: %d/%d (random payloads x random gate window) round-trip with no in-window send"
           !fuzz_ok fuzz_n) (!fuzz_ok = fuzz_n);

  Printf.printf "\n";
  if !fails = 0 then
    Printf.printf
      "uart_rtscts: C1 RTS/CTS complete -- TX firmware gates each frame on CTS (WAITPIN) and pauses \
       while deasserted; an independent oracle confirms no frame is ever launched during a CTS-deassert \
       window and every payload resumes intact; the receiver buffer model asserts RTS when near full and, \
       honoured by the TX, never overflows (while the same rate overflows without flow control).\n"
  else (Printf.eprintf "uart_rtscts: %d FAILED\n" !fails; exit 1)
