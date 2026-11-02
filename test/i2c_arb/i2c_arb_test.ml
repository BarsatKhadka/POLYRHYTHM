(* i2c_arb_test.ml -- C3 remaining: I2C multi-controller arbitration + general call.

   (a) MULTI-CONTROLLER ARBITRATION on the wired-AND bus.  Two controllers start a
       transaction simultaneously and shift their address out MSB-first.  Each
       drives the open-drain SDA line as: bit 1 = RELEASE (HiZ, floats high via the
       pull-up), bit 0 = DRIVE LOW (dominant).  The physical bus is the wired-AND of
       both drives.  At the first bit where they differ, the controller sending 1
       (released) reads the line LOW -- the A11 read-while-drive discipline
       (`uio_mismatch = uio_oe & intended_high & read_low` in src/pe_soc.v: drove-1
       -read-0 => lost) -- so it loses arbitration and BACKS OFF (releases SDA,
       raises a lost flag, stops).  The controller sending the dominant 0 never sees
       a mismatch and WINS, its message passing on the bus uncorrupted.

       We model BOTH controllers (each a program on the frozen ISA) and the
       wired-AND bus, run each in the emulator against the bus it reads back, and:
         - assert the firmware flags: winner sets `won`, loser sets `lost`;
         - assert the loser YIELDS -- it releases SDA so it stops pulling the bus;
         - an INDEPENDENT oracle reconstructs the physical bus (wired-AND of the two
           emitted waveforms), decodes the address that survived, and confirms it is
           the higher-priority (numerically lower) address = the winner.
       Swept over many address pairs + a fuzz, with the BRPIN-based loss detector
       matching a from-scratch arbitration reference every time.

   (b) GENERAL CALL (address 0x00) accepted by ALL targets.  A controller emits the
       general-call address on the bus; an independent decoder recovers it, and
       every target -- regardless of its own address -- accepts it, while a normal
       address is accepted only by the matching target.

   Honesty boundary: emulator model on the frozen verbs. The loss detector is BRPIN
   reading SDA at the clock-high instant -- the firmware-visible form of the A11
   `contention` flag, which the RTL raises in hardware by comparing driven-vs-read
   on the uio pins (src/pe_soc.v lines ~124-176). The wired-AND bus is modelled
   (is_high treats HiZ as high = the pull-up); on silicon it is the physical open-
   drain net. Arbitration here is deterministic and synchronous, so the two
   controllers are composed analytically and cross-checked against the per-firmware
   emulator runs -- true concurrent RTL contention is the self-composition proof
   (E7), tracked separately. *)

open Isa

let fails = ref 0
let check name c = Printf.printf "  [%s] %s\n" (if c then "PASS" else "FAIL") name; if not c then incr fails

(* ---- pins / timing ---- *)
let sda = 4 and scl = 5 and wonpin = 6 and lostpin = 7 and unused = 8
let hp = 10                                   (* clock half-period *)
let nbits = 8                                 (* 7-bit address + R/W *)
let abit addr k = (addr lsr (nbits - 1 - k)) land 1   (* MSB-first *)

(* ============================================================= *)
(*  Arbitration REFERENCE (from scratch): compose the two drives *)
(*  on the wired-AND bus and apply the drove-1-read-0 rule.      *)
(*  Returns (bus_bits, a_won, b_won, a_lost_at, b_lost_at).      *)
(* ============================================================= *)
let arbitrate a b =
  let active_a = ref true and active_b = ref true in
  let lost_a = ref (-1) and lost_b = ref (-1) in
  let bus = Array.make nbits 1 in
  for k = 0 to nbits - 1 do
    let ba = abit a k and bb = abit b k in
    let da = if !active_a then ba else 1 in          (* released when inactive *)
    let db = if !active_b then bb else 1 in
    let busbit = da land db in                       (* wired-AND: dominant 0 *)
    bus.(k) <- busbit;
    if !active_a && ba = 1 && busbit = 0 && !lost_a < 0 then (active_a := false; lost_a := k);
    if !active_b && bb = 1 && busbit = 0 && !lost_b < 0 then (active_b := false; lost_b := k)
  done;
  (bus, !active_a, !active_b, !lost_a, !lost_b)

(* bus input seen by a controller (the wired-AND = winner's address bits). *)
let bus_input bus pin t =
  if pin <> sda then true
  else
    let k = t / (2 * hp) in
    if k < 0 || k >= nbits then true
    else bus.(k) = 1

(* ============================================================= *)
(*  CONTROLLER firmware (frozen ISA): shift [addr] MSB-first on   *)
(*  open-drain SDA; after releasing a bit (=1) BRPIN-read SDA --  *)
(*  if it reads LOW we lost (back off: release SDA, flag, halt).  *)
(* ============================================================= *)
let arb_fw addr =
  (* placeholder token for the loss-detect BRPIN (target patched after layout) *)
  let per_bit k =
    let b = abit addr k in
    let drive = set ~pin:sda ~delay:0 (if b = 1 then HiZ else Low) in
    let scl_hi = set ~pin:scl ~delay:hp HiZ in       (* clock rises (sample point) *)
    let scl_lo = set ~pin:scl ~delay:hp Low in        (* clock falls *)
    if b = 1 then [ `I drive; `I scl_hi; `Brpin; `I scl_lo ]
    else [ `I drive; `I scl_hi; `I scl_lo ]
  in
  let prefix = List.concat (List.init nbits per_bit) in
  let prefix_len = List.length prefix in
  let lost_idx = prefix_len + 2 in                    (* after the 2-instr success block *)
  let end_idx = prefix_len + 4 in
  let resolved =
    List.map (function
        | `I i -> i
        | `Brpin -> brpin ~pin:sda ~level:0 ~target:lost_idx)  (* SDA low => lost *)
      prefix
  in
  let success = [ set ~pin:wonpin ~delay:0 High
                ; brpin ~pin:unused ~level:1 ~target:end_idx ] in  (* unused idle high => halt *)
  let lost = [ set ~pin:sda ~delay:0 HiZ               (* YIELD: release the bus *)
             ; set ~pin:lostpin ~delay:0 High ] in     (* then fall off the end => halt *)
  Array.of_list (resolved @ success @ lost)

let lvl events pin = Emu.is_high (Emu.level_at events ~idle:Emu.L0 ~pin ~t:1_000_000)

(* ============================================================= *)
(*  INDEPENDENT oracle: reconstruct the physical open-drain bus   *)
(*  = wired-AND of the two emitted waveforms, find SCL rising     *)
(*  edges on that bus, and decode the surviving address MSB-first.*)
(* ============================================================= *)
let decode_bus eva evb =
  (* physical open-drain net = wired-AND of the two emitted waveforms *)
  let net pin t =
    Emu.is_high (Emu.level_at eva ~idle:Emu.L1 ~pin ~t)
    && Emu.is_high (Emu.level_at evb ~idle:Emu.L1 ~pin ~t)
  in
  (* SCL idles high (pull-up) and is driven high in the 1st half of each bit
     window [k*2hp, k*2hp+hp); sample SDA at that clock-high centre, MSB-first. *)
  (* require SCL driven high at the sample instant (the bit's clock-high phase) *)
  let v = ref 0 in
  for k = 0 to nbits - 1 do
    let t = k * 2 * hp + hp / 2 in
    if net scl t && net sda t then v := !v lor (1 lsl (nbits - 1 - k))
  done;
  !v

(* run one address pair through both the reference and the emulator *)
let run_pair a b =
  let bus, a_won, b_won, a_lost, b_lost = arbitrate a b in
  let inp = bus_input bus in
  let eva = (Emu.run ~input:inp (arb_fw a)).Emu.events in
  let evb = (Emu.run ~input:inp (arb_fw b)).Emu.events in
  let decoded = decode_bus eva evb in
  (bus, a_won, b_won, a_lost, b_lost, eva, evb, decoded)

(* ============================================================= *)
(*  (b) GENERAL CALL                                              *)
(* ============================================================= *)
let gc_emit byte =
  Array.of_list
    (List.concat
       (List.init nbits (fun i ->
            let b = (byte lsr (nbits - 1 - i)) land 1 in
            [ set ~pin:sda ~delay:0 (if b = 1 then HiZ else Low)
            ; set ~pin:scl ~delay:hp HiZ
            ; set ~pin:scl ~delay:hp Low ])))

let gc_decode events =
  (* SDA sampled at each bit's clock-high centre, MSB-first (open-drain idle high) *)
  let v = ref 0 in
  for k = 0 to nbits - 1 do
    let t = k * 2 * hp + hp / 2 in
    if Emu.is_high (Emu.level_at events ~idle:Emu.L1 ~pin:sda ~t) then
      v := !v lor (1 lsl (nbits - 1 - k))
  done;
  !v

let general_call = 0x00
(* a target accepts a received address iff it matches its own OR it is the
   general-call address 0x00 (accepted by every target). *)
let target_accepts ~own recv = recv = own || recv = general_call

(* ============================================================= *)
let hx = Printf.sprintf "0x%02X"

let () =
  Random.init 0xA2B;
  Printf.printf "=== I2C multi-controller arbitration + general call (C3 remaining) ===\n";

  (* ---------- (a) arbitration: representative pairs ---------- *)
  Printf.printf "\n-- (a) multi-controller arbitration (wired-AND, A11 drove-1-read-0 = lost) --\n";
  let pairs = [ (0x48, 0x62); (0x7F, 0x00); (0x50, 0x23); (0x11, 0x10); (0x40, 0x41); (0x08, 0x48) ] in
  let arb_ok = ref true in
  List.iter (fun (a, b) ->
      let _bus, a_won, b_won, a_lost, b_lost, eva, evb, decoded = run_pair a b in
      let winner_addr = min a b and loser_lost_at = if a < b then b_lost else a_lost in
      (* firmware flags: winner sets won & not lost; loser sets lost & not won *)
      let wa = lvl eva wonpin and la = lvl eva lostpin in
      let wb = lvl evb wonpin and lb = lvl evb lostpin in
      let a_is_winner = a < b in
      let flags_ok =
        if a_is_winner then (wa && not la && lb && not wb)
        else (wb && not lb && la && not wa) in
      (* loser yields: released SDA at the end (floats high) *)
      let loser_ev = if a_is_winner then evb else eva in
      let yielded = lvl loser_ev sda in                 (* HiZ => high via is_high *)
      let ok = a_won <> b_won              (* exactly one wins *)
               && (if a_is_winner then a_won else b_won)
               && decoded = winner_addr    (* oracle: surviving address = winner *)
               && flags_ok && yielded && loser_lost_at >= 0 in
      Printf.printf
        "    A=%s B=%s : winner=%s loser-lost@bit%d bus-decoded=%s flags=%b yield=%b %s\n"
        (hx a) (hx b) (hx winner_addr) loser_lost_at (hx decoded) flags_ok yielded
        (if ok then "ok" else "BAD");
      if not ok then arb_ok := false)
    pairs;
  check "arbitration: dominant-0 (lower address) wins; loser detects mismatch and yields; oracle agrees" !arb_ok;

  (* ---------- (a) arbitration: cross-check firmware vs reference, fuzz ---------- *)
  let fuzz_n = 3000 in
  let fok = ref 0 in
  for _ = 1 to fuzz_n do
    let a = Random.int 256 in
    let b = (a + 1 + Random.int 255) land 0xFF in       (* distinct *)
    if a <> b then begin
      let _bus, a_won, b_won, _al, _bl, eva, evb, decoded = run_pair a b in
      let winner_addr = min a b and a_is_winner = a < b in
      let wa = lvl eva wonpin and la = lvl eva lostpin in
      let wb = lvl evb wonpin and lb = lvl evb lostpin in
      let flags_ok =
        if a_is_winner then (wa && not la && lb && not wb)
        else (wb && not lb && la && not wa) in
      let loser_ev = if a_is_winner then evb else eva in
      if a_won <> b_won && decoded = winner_addr && flags_ok && lvl loser_ev sda then incr fok
    end else incr fok
  done;
  check (Printf.sprintf "arbitration fuzz: %d/%d random pairs -- firmware loss-detect matches reference, winner survives"
           !fok fuzz_n) (!fok = fuzz_n);

  (* ---------- (b) general call ---------- *)
  Printf.printf "\n-- (b) general call (address 0x00 accepted by all targets) --\n";
  let target_addrs = [ 0x11; 0x22; 0x48; 0x50; 0x7A ] in
  (* emit the general-call address; decode it; every target must accept *)
  let gc_events = (Emu.run (gc_emit general_call)).Emu.events in
  let gc_recv = gc_decode gc_events in
  let all_accept = List.for_all (fun own -> target_accepts ~own gc_recv) target_addrs in
  Printf.printf "    general call: emitted=%s decoded=%s accepted-by-all=%b\n"
    (hx general_call) (hx gc_recv) all_accept;
  check "general call: controller emits 0x00, oracle decodes 0x00, EVERY target accepts"
    (gc_recv = general_call && all_accept);
  (* a normal (non-zero) address is accepted only by the matching target *)
  let normal = 0x48 in
  let ev_n = (Emu.run (gc_emit normal)).Emu.events in
  let recv_n = gc_decode ev_n in
  let acceptors = List.filter (fun own -> target_accepts ~own recv_n) target_addrs in
  Printf.printf "    normal addr %s: decoded=%s accepted-by=%s\n"
    (hx normal) (hx recv_n)
    (String.concat "," (List.map hx acceptors));
  check "selectivity: a normal address is accepted only by the one matching target (0x00 is special)"
    (recv_n = normal && acceptors = [ normal ]);
  (* a non-zero address owned by nobody is accepted by nobody (0x00 isn't 'accept all') *)
  let orphan = 0x33 in
  let recv_o = gc_decode (Emu.run (gc_emit orphan)).Emu.events in
  check "selectivity: a non-zero unowned address is accepted by no target"
    (recv_o = orphan && not (List.exists (fun own -> target_accepts ~own recv_o) target_addrs));

  Printf.printf "\n";
  if !fails = 0 then
    Printf.printf
      "i2c_arb: C3 arbitration+general-call complete -- two controllers arbitrate on the wired-AND bus; the \
       dominant-0 (higher-priority, lower) address wins while the loser detects the A11 drove-1-read-0 \
       mismatch and yields (releases SDA), cross-checked firmware-vs-reference over %d+ pairs by an \
       independent bus-decoder; and the general-call address 0x00 is accepted by every target while normal \
       addresses stay selective.\n"
      (fuzz_n + List.length pairs)
  else (Printf.eprintf "i2c_arb: %d FAILED\n" !fails; exit 1)
