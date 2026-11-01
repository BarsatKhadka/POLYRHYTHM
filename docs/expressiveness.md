# PE-Chip expressiveness — which protocols the ISA can express

> **Checklist item B10.** A reasoned statement (a **proof sketch**, not a mechanization)
> of the class of protocols the 7-verb appointment ISA expresses, parameterized by the
> real machine numbers, argued in both directions, with **boundary counterexamples** and a
> cross-check against every implemented protocol and the named frontier goals (G8).
>
> Claim discipline (STANDARD.md §I5 / `evidence.md`): this is a **proof sketch**. The two
> directions are argued informally from the emulator semantics (`lib/emu/emu.ml`) and the
> sequencer RTL (`lib/seq/seq.ml`); the only mechanized pieces it leans on are the
> per-firmware schedulability certificate (B3), the wrap-safe-time proof (A1,
> `formal/wrap_safe_time_z3.py`) and the DSL→ISA translation check (E10). Where a number is
> "as built" vs "adopted (ISA v2)" it says so.

---

## 1. The statement

> **Theorem (sketch).** A PE-Chip program realizes exactly a **deterministic timed Mealy
> transducer over 1-tick-quantized discrete time, extended with a bounded number of bounded
> integer counters and a bounded output-reordering buffer** — a strict, finite-state
> subclass of deterministic timed automata (Alur–Dill) in which the dense real-valued clocks
> are replaced by a single integer time base advanced only by constant output delays, and
> memory is fixed-width. Call this class **DTT-BC** (Deterministic Timed Transducer with
> Bounded Counters), parameterized by
>
> **(W_c, K, N, Δt_res, L_react, H, W_t, P_max, W_s)**.
>
> A protocol is expressible on PE-Chip **iff** its required input/output timing relation can
> be realized by some DTT-BC whose demands fit inside those parameters — equivalently, iff it
> passes the three machine-level admission conditions of §4 (quantization, throughput+runway,
> horizon) with finite, fixed-width state.

DTT-BC is *below* a general timed automaton in two deliberate ways, and *above* a plain
Mealy machine in one:

- **Below a timed automaton:** time is **integer and quantized to one clock tick** — there
  are no dense-time guards, no sub-tick edge placement, and the only "clock constraint" a
  transition may impose is "fire this output edge a constant Δt ticks after the previous
  one." There is also no live clock *comparison* on input: an input is a **point-in-time
  level sample** taken behind a full-queue-drain barrier (§6 execution_spec), not a timed
  guard over a free-running clock.
- **Below Turing / pushdown:** all memory is fixed width (shift register, two counters, the
  bounded queue). There is **no stack** (`CALL`/`RET` explicitly rejected, ROADMAP open-Q 6)
  and **no heap/packet buffer** (A10 not built). The whole configuration space is finite, so
  the machine is a **finite automaton**, not a counter machine in the Minsky sense — the
  "counters" are bounded and cannot simulate unbounded counting.
- **Above a plain Mealy machine:** outputs carry **timing as data** — an edge is scheduled
  at an absolute fire-time into an N-deep priority buffer, decoupled from instruction count
  (`docs/architecture.md` §1; `lib/emu/emu.ml:77-90`), so the transducer emits *timed* words,
  not just sequences.

---

## 2. The parameters (as built, with the ISA-v2 adopted values)

| symbol | meaning | value (as built) | source | adopted (ISA v2) |
|---|---|---|---|---|
| **K** | number of loop counters | **2** (`ctr_a`, `ctr_b`) | `lib/seq/seq.ml:34-35`; arch §7 | 2 |
| **W_c** | width of each loop counter | **8 bits** → counts 0..255 | `lib/seq/seq.ml:34-35`, `SETC` loads `select operand 7 0` (`:85`); arch §7 | 8 |
| **N** | output-reordering buffer depth (PIFO) | **16** appointments | `rtl/pifo.ml:14`; arch §5 | 16 |
| **Δt_res** | timing resolution = one tick = one clock | **1 cycle = 20 ns @ 50 MHz** | arch §10b; one cycle is the finest expressible step | 20 ns (10 ns if A12→100 MHz) |
| **L_react** | input-reaction latency (live pin change → earliest dependent output) | **≈4–8 ticks** (derivation §3) | `lib/seq/seq.ml` (two-phase fetch, sync), §6/§10 execution_spec | ≈6–8 (with A6 synchronizer) |
| **H** | scheduling horizon (longest single contiguous timed schedule / look-ahead) | **< 2¹⁶ = 65 536 ticks ≈ 1.31 ms**; wrap-safe window = 2¹⁵ = 32 768 ticks ≈ 0.65 ms | execution_spec §4; `docs/wrap_safe_time.md` | **H = 2³¹ ≈ 42.9 s** (32-bit time, A1) |
| **W_t** | time-base / key width | **16 bits** | `lib/seq/seq.ml:36`, `rtl/pifo.ml:15` | **32 bits** (A1) |
| **P_max** | program length (control states) | **≤ 512 instructions** (PC 9-bit) | `lib/seq/seq.ml:32`; arch §4 | ≤512 (or 1024 w/ 4 KB SRAM) |
| **W_s** | shift-register width (per-frame datapath memory) | **32 bits** | `lib/seq/seq.ml:33` | 32 |

Two honesty notes the parameters make explicit:

1. **The counter field is 16 bits in the ISA but 8 bits in the hardware.** `SETC`'s operand
   is a 16-bit immediate (`lib/isa/isa.ml:51,102`) and the *emulator* keeps `ca/cb` as native
   OCaml ints (`lib/emu/emu.ml:48`), but the **RTL truncates to the low 8 bits**
   (`lib/seq/seq.ml:85`). So the authoritative, silicon-true counting bound is **W_c = 8**:
   one loop runs ≤ 256 iterations, two nested loops ≤ 2⁸·2⁸ = 65 536, and beyond that you must
   unroll into ≤ P_max instructions. Programs that rely on the emulator's wider ints would be a
   model/RTL divergence (a differential-test target, E15), not an expressible protocol.
2. **The horizon is 16-bit today.** A single uninterrupted timed schedule must stay under
   2¹⁶ ticks or the time base wraps and mis-orders keys (execution_spec §4). A1 proves the
   RFC-1982 fix and adopts 32-bit time; until that lands, H ≈ 1.31 ms is a real admission bound,
   not a theoretical one (see the servo/DMX near-boundary cases in §7).

---

## 3. Deriving L_react (the reaction latency)

L_react is the number of ticks between a **live pin change** and the **earliest dependent
output edge** — the quantity G5 benchmarks and the one that decides whether a turnaround-timed
protocol is in the class. It is the sum of the pipeline stages a reaction must traverse:

```
  L_react = S + D + F + Q + E

  S  input synchronization      0  as built (combinational, unsynchronized — execution_spec §10)
                                2  recommended A6 two-flop synchronizer
  D  reactive-read alignment    0..2  BRPIN/WAITPIN reads pin_in only on its execute phase
                                      (fetch_phase=1); two-phase fetch re-tests every 2 ticks,
                                      and the read is gated by sync_ok=q_empty (lib/seq/seq.ml:52)
  F  fetch the dependent SET     2  two-phase fetch: present PC (1) + decode/execute+enqueue (1)
  Q  enqueue → PIFO head         1  insert registers and presents as the min head
  E  fire + drive pin            1  tb ≥ head_key pops and drives the pin register (src/pe_soc.v:82)
```

- **As built, best case:** 0 + 0 + 2 + 1 + 1 = **4 ticks** (≈ 80 ns @ 50 MHz).
- **With the A6 synchronizer, typical–worst:** 2 + (0..2) + 2 + 1 + 1 = **6–8 ticks**
  (≈ 120–160 ns @ 50 MHz).

This assumes the reactive-rebase fix `now ← tb` on resolution (execution_spec §7), so the
dependent appointment's key is not stranded behind an advanced time base. L_react is a *floor*:
a protocol whose specification demands a dependent output sooner than L_react ticks after an
input edge is **outside the class on this machine** regardless of how it is coded.

---

## 4. The three admission conditions (what "fits the parameters" means operationally)

A DTT-BC fits PE-Chip iff all three hold. These are exactly the checks the toolchain already
performs or is specified to perform, so expressibility is *decidable per firmware*:

1. **Quantization.** Every required edge lands on a tick boundary (an integer multiple of
   Δt_res), and no two distinct-time edges are closer than one tick. Coincident edges use the
   `chain` bit / tie-break (arch §5, execution_spec §5). *Violated by sub-tick timing.*
2. **Throughput + runway (B3 certifier).** `instructions-per-bit × 2 ≤ cycles-per-bit`
   (two-phase fetch, arch §6a) **and** every appointment is enqueued by its fire-time
   (assumption A2, the runway, discharged per firmware by `test/schedcert`). This is what keeps
   the N=16 queue non-empty-when-due; it is the schedulability edge of the class.
   *Violated when a bit period is too short for even the minimal instruction budget.*
3. **Horizon + fixed memory.** The longest single contiguous timed schedule is < H ticks, the
   per-frame datapath state fits W_s = 32 bits, and any counting loop fits W_c = 8 (nest for
   2¹⁶, else unroll ≤ P_max). *Violated by continuous streams, large packet buffers, or
   counts beyond the counters.*

---

## 5. Direction A — every DTT-BC within the parameters is implementable (completeness)

Given a DTT-BC that respects §2/§4, residualize it onto the ISA (this is the DSL→ISA path,
`docs/framework.md`, checked per-compile by E10):

- **Control states** → instruction addresses in the ≤512-word program (`BRNZ`/`BRPIN`
  targets are 9-bit, `lib/isa/isa.ml:106-109`).
- **A timed output edge** "emit value v on pin p, Δt after the previous edge" → `SET p, v
  [Δt]` or, for a shifted bit, `SHIFT p [Δt]` (`lib/emu/emu.ml:77-90`). Because **timing is
  data**, the Δt operand is independent of how many control instructions ran in between
  (arch §1) — the defining property that lets the construction ignore instruction overhead.
- **Bounded counting loops** → `SETC c,n` + `BRNZ c,target` (≤256 per counter; nest the two
  for ≤65 536; else unroll, arch §11 open-Q 6).
- **Input-conditioned branches** → `BRPIN p,level,target` / `WAITPIN p,level`, each taken
  after the full-drain barrier so the pins are at the program's `now` (sync rule, arch §6).
- **Line coding / CRC / stuffing / shift direction & width** → `SET cfg` into the transform
  socket and shifter config (arch §8; `lib/emu/emu.ml:40-41,73-76`), so the automaton's
  output *alphabet transformation* is free of per-bit instructions.

The certifier (condition 2) refuses any residualization that would miss a deadline, and the
wrap-safe horizon (condition 3) bounds the schedule length. So any DTT-BC meeting the three
conditions compiles to a program whose emitted timed word equals the automaton's output
relation. *(Sketch: this is a construction, not a mechanized universality theorem; the
machine-checked fragment is the per-example `compile == interp`, E10.)*

## 6. Direction B — every program realizes such an automaton (soundness)

The emulator (`lib/emu/emu.ml:57-114`) is a **total deterministic transition system** whose
configuration is

```
  (pc ∈ [0,512),  shifter ∈ 2³²,  ca,cb ∈ 2⁸,  now ∈ 2^W_t,  {msb_first,width} config,
   queue of ≤ N appointments)
```

Each verb is a total function of the configuration and, for `BRPIN`/`WAITPIN`, one
synchronized point-in-time input level:

- `LOAD/SETC/BRNZ/BRPIN/WAITPIN` do **not** advance time; `SET/SHIFT` advance `now` by a
  **constant** Δt and emit one appointment (`lib/emu/emu.ml:71-110`).
- Config binds at **enqueue** and the queued appointment is an immutable snapshot
  (execution_spec §9 invariant), so the emitted waveform is a *pure function of the input
  trace* — the transducer is deterministic.
- No verb grows memory: `shifter`, `ca`, `cb` are fixed width; the queue is bounded at N;
  there is no stack or heap. Hence the reachable state space is finite and the I/O behavior
  is a **finite deterministic timed Mealy transducer emitting through an N-bounded buffer** —
  i.e. a DTT-BC within exactly the §2 parameters.

So the ISA expresses **no more** than DTT-BC, and by §5 **no less**. The class is tight.

---

## 7. Boundary counterexamples — protocols just **outside** the class

Each names the single admission condition (§4) it breaks.

1. **Unbounded memory / large packet buffers — breaks §4.3 (fixed memory).**
   *Ethernet framing that must buffer or parse a whole frame before replying* (ARP/ICMP
   needs the ≤1500-byte frame held to compute/verify CRC32 and build the response). PE-Chip
   has a 32-bit shifter and a 16-deep *runway* queue — **no packet buffer** (A10 unbuilt). The
   same wall hits **HDLC / PPP with arbitrary-length frames** and **USB bulk transfers whose
   state spans packets**. Expressible only up to what streams through W_s = 32 bits without
   retention; anything requiring "remember the last kilobyte" is out.

2. **Sub-cycle edge placement — breaks §4.1 (quantization).**
   *100BASE-TX (125 Mbaud, MLT-3)* needs 8 ns symbols; *USB high-speed (480 Mbit/s)* needs
   ~2 ns edges. One tick is 20 ns at 50 MHz (10 ns even at 100 MHz, A12), so these demand
   edges **finer than the timing resolution**. No DDR/delay-tap output exists (A15 unbuilt).
   Any protocol whose edge grid is not an integer multiple of one clock is unrepresentable —
   the quantization is the hard floor.

3. **Response faster than the reaction latency — breaks §4 via L_react (§3).**
   *Full-speed USB (12 Mbit/s)* turnaround. A device must begin its handshake within the
   inter-packet gap (~1–7.5 bit times ≈ 83–625 ns). The bit time is 83.3 ns ≈ 4.17 ticks,
   while L_react ≈ 6–8 ticks (120–160 ns) with the synchronizer — i.e. **1.5–2 bit times just
   to turn an input into the first dependent output**, which eats the tight end of the
   turnaround. The reaction is physically too slow for the spec, independent of code quality.

4. **Counting beyond the counter width — breaks §4.3 (W_c = 8).**
   Any single loop needing **> 256 iterations** (e.g. counting a 512-byte DMX universe or a
   long Ethernet preamble/bit run in one counter) overflows an 8-bit counter. Two nested
   counters reach 65 536 and unrolling reaches ≤512 instructions, but a protocol that must
   count further in bounded program space — or must count *data-dependently* beyond those
   bounds — is out. (This is the precise sense in which the "counters" are bounded and the
   machine stays finite-state rather than a Minsky counter machine.)

A fifth, machine-specific boundary worth stating: **horizon — breaks §4.3 (H).** A single
*continuous* timed schedule longer than H (1.31 ms as built; ~0.65 ms wrap-safe window) wraps
the 16-bit time base. This is lifted to ~42.9 s by the adopted 32-bit time (A1) but is a real
limit today — and it is where two *implemented* protocols sit awkwardly (§8).

---

## 8. Cross-check against every implemented protocol

**33 protocols** are generated from the one ISA and checked by independent oracles (ROADMAP
C7; `test/breadth` 16, `test/breadth2` 9, plus the core UART/SPI/I2C/JTAG/PS2/WS2812/1-Wire/
sealed-Manchester set). Grouped by how they sit in the class:

| class in DTT-BC terms | protocols | admission notes |
|---|---|---|
| **Pure timed output schedules** (master/emitter; no input) | UART TX, SPI master, I2C master, SWD, 9-bit UART/Modbus, Servo PWM, IR-NEC, DShot, CAN (level + bit-stuffed), Stepper, WS2811/WS2812, SENT, BMC/S-PDIF/AES3, Gray-code bus, Triac dimmer, PWM duty, APA102, RC5, DMX512, LIN, MIDI, SDI-12, I2S, DCC, Wiegand | satisfy §4 trivially: bounded delta-timed edges within H, ≤2 instr/bit × 2-phase well under cyc/bit |
| **Clock-followers / reactive** (sync every bit) | PS/2 (host-RX), SPI slave, I2C slave, JTAG slave, UART RX | all **slow** (PS/2 ≈ 3000 cyc/bit, I2C 500), so L_react and the full-drain barrier cost nothing (arch §6) |
| **Transform-socket assisted** | USB low-speed (33 cyc/bit, NRZI+stuff+CRC5/16), CAN w/ CRC15, Ethernet 10BASE-T **TX only** (streaming mode) | inside **iff** encoding is hardware (A9) and, for 10BASE-T, the streaming producer feeds the queue; RX clock recovery is **out** (needs A3 input appointments, not built) |

Every implemented protocol lies **inside** the class. Two sit **awkwardly near the boundary**,
and both are honest flags rather than failures:

- **Servo PWM near the horizon boundary.** A real RC servo frame is **20 ms** = 1 000 000
  ticks @ 50 MHz, which **exceeds the 16-bit horizon H ≈ 1.31 ms** — it would wrap `now` more
  than once. The implemented test (`test/breadth`, `servo_prog`) uses a **scaled 20 000-tick**
  frame that fits, so the *test* is inside, but a *true-rate* servo is only expressible after
  the adopted 32-bit time (A1 explicitly lists a "20 ms servo frame + wrapping twice"). This is
  the clearest case where an implemented protocol is inside only at reduced scale.
- **DMX512 near the horizon/counting boundary.** A full 513-slot DMX universe is ~22 ms and
  512+ byte-frames; the implemented test emits a **single byte**. Full-universe DMX would both
  cross H and want a count beyond W_c = 8 (→ nest/unroll). Inside per-byte, boundary-adjacent
  per-universe.

One more to name precisely: **SPI at 10 MHz** is the tightest *throughput* case among committed
protocols — 5 cycles/bit, and `instr/bit × 2 = 4 ≤ 5` **only because of side-set** (2 instr/bit);
the naive 4-instr/bit coding would be 8 > 5 and fall outside condition §4.2 (arch §6a). It is
inside, but with the least slack — the schedulability edge of the committed set.

---

## 9. Frontier goals (G8) mapped to the exact limit they hit

| G8 frontier goal | bit/symbol time @ 50 MHz | the specific limit (from §7) | verdict |
|---|---|---|---|
| **Full-speed USB, 12 Mbit/s** | 83.3 ns ≈ **4.17 ticks/bit** | **(3) reaction latency** (L_react ≈ 6–8 ticks > turnaround's tight end) **and** **(2)/§4.2 throughput** (needs ≤2 instr/bit *including* all encoding — 8× tighter than low-speed's 33 cyc/bit) | **out** — two independent limits; low-speed USB (33 cyc/bit) stays **in** |
| **Faster Ethernet (100BASE-TX)** | 8 ns/symbol | **(2) sub-cycle edge placement** (8 ns < 20 ns tick) **+ (1) packet buffer** (CRC32 over full frame) **+** analog PHY | **out** — resolution floor; needs a different machine class |
| **10BASE-T RX** (vs the TX stretch that is in) | 50 ns half-bit | needs **clock recovery from edge timestamps** (A3 input appointments) — no sub-tick sampling path | **out until A3**; 10BASE-T **TX** is in via streaming mode |

The pattern: the frontier goals do not fail for one reason — **full-speed USB** fails on
*reaction latency and throughput*, **faster Ethernet** on *quantization and buffering*. That is
precisely why ROADMAP treats low-speed USB and 10BASE-T **TX** as the committed stretch (C5/C6)
and the faster variants as frontier probes whose job is to *document the limit* (G8), not to be
met.

---

## 10. Summary

- **Class:** deterministic timed Mealy transducers over 1-tick-quantized time with K bounded
  integer counters and an N-bounded output-reordering buffer — a strict finite-state subclass
  of deterministic timed automata (**DTT-BC**).
- **Parameters (as built):** K = 2 counters of **W_c = 8 bits**, queue depth **N = 16**,
  timing resolution **Δt_res = 1 tick = 20 ns**, reaction latency **L_react ≈ 4–8 ticks**,
  horizon **H < 2¹⁶ ≈ 1.31 ms** (→ 2³¹ ≈ 42.9 s once 32-bit time A1 lands), program ≤ 512
  instructions, shifter 32 bits.
- **Boundaries:** (1) unbounded memory / large packet buffers (Ethernet framing), (2) sub-cycle
  edge placement (100BASE-TX, USB-HS), (3) response faster than L_react (full-speed USB
  turnaround), (4) counting beyond the 8-bit counters — plus the 16-bit **horizon** until A1.
- **Cross-check:** all 33 implemented protocols are inside; **Servo** and **DMX512** are inside
  only at reduced scale (true-rate frames exceed the 16-bit horizon), and **SPI 10 MHz** is the
  tightest throughput case (inside only via side-set).
- **Frontier (G8):** full-speed USB hits reaction-latency + throughput; faster Ethernet hits
  quantization + buffering; 10BASE-T RX awaits input appointments (A3).

*Status: proof sketch (B10). The two directions are argued from the emulator semantics and the
sequencer RTL; the mechanized supports are B3 (schedulability), A1 (wrap-safe horizon) and E10
(DSL→ISA). A full mechanization of the class correspondence is out of scope for B10 and is not
claimed.*
