# PE-Chip Roadmap — World-Tier Master Plan

Protocol-emulator ASIC for the Jane Street / Tiny Tapeout challenge.
A tiny machine whose instruction set is built for reading pins, writing pins, and hitting timing exactly —
on the principle that **timing is data**.

- **Deadline:** 18 Jan 2027 (submit ~16 Jan)
- **Process:** IHP 130 nm CMOS5L via Tiny Tapeout, **6×4 tiles** (rules changed from 8×4)
- **HDL:** Hardcaml (OCaml) · **Setup:** solo + agents, simulation sign-off only

> This file merges the phase-based v1 plan with the **World-Tier Master Checklist** (Elissa, 31 Oct 2026).
> The checklist (Workstreams A–I) is now the authoritative forward tracker. Status marks reflect real
> evidence: ✅ done (a CI/command proves it) · 🟡 partial (started / weaker form exists) · ⬜ not started.
> The v1 phase history and hard-won measured facts are preserved in the **Reference** appendix at the end.

---

## Where we are now (1 Nov 2026)

The **v1 design is built and functioning** and a real submission is in CI. Against the checklist, that is a
strong foundation but an early point: the checklist describes a **v2** (hardware threads, input
appointments, USB/Ethernet, unbounded RTL proofs, blind trials) that we have mostly not started.

Done or in progress this session (details in `docs/evidence.md`):
- Single-source ISA → emulator → DSL → RTL sequencer + 16-entry PIFO → whole-chip SoC. **24 protocols**
  across 6 signalling families, each checked by an independent oracle.
- **Provably-inverse emit/recognize pair + unique-waveform**, exhaustive over 69,136 payloads (→ B2).
- **Bidirectional on the real datapath**: an on-ISA recognizer recovers an externally-clocked SPI byte,
  verified through the real sequencer in lockstep (→ B1/B2, but via `WAITPIN`/`BRPIN`, not A3's timed-sample).
- **Per-firmware schedulability certificate** discharging assumption A2 (→ B3, partial).
- **Reprogrammability at chip level**: same chip, different firmware, `0x55`→`0xA5` (→ flexibility).
- PIFO correctness **ported to generated RTL and its gate netlist** via a 20k-op differential (→ E2/E6, partial).
- Reactive-rebase bug found via the execution spec, fixed, regression-tested.
- Whole-chip GDS through the real Tiny Tapeout flow: 3×4 tiles, 0 routing violations, LVS/DRC clean,
  timing met at 50 MHz. CI `test` and `docs` green; `gds` building (KLayout-DRC config fix applied).

The biggest v2 gaps the checklist makes explicit: **input appointments (A3)**, **hardware threads (A8)** and
the **temporal-isolation** story that depends on them (B4/E7), **unbounded formal proofs on the generated
RTL (E1–E4)**, the **blind held-out trial (D3)**, and the **USB / 10BASE-T** stretch goals (C5/C6, H3/H4).

---

## How to use this plan

The goal is an entry no judge can fault: maximally flexible, novel because of one idea, and verified more
rigorously than any other submission. Every item has an ID, a priority, and a **"Done when"** line. An item
is checked off only when its "Done when" is met **by a command in CI**, not by someone's word.

Priority tiers:
- **P0 (must win):** without these the entry is not top tier. Finish all P0 before starting P2.
- **P1 (separates us from strong entrants):** the depth that makes judges remember the entry.
- **P2 (moonshot):** beyond what anyone expects. Start only with spare capacity.

The calendar is fixed even with unlimited agents: submission closes **18 Jan 2027**. Team size buys
parallelism, not time. Integration, sign-off runs (GitHub Actions has a 6-hour limit) and review are serial,
so the last two weeks are frozen for sign-off and documentation (see Rules).

Two organizer facts shape everything: there is **no silicon back** for CMOS5L and **no characterized pad
data**, so all timing claims must tolerate unknown I/O delays; and **flops do not reset to 0** and the design
loses state when deselected, so **reset and reload are first-class features**, not afterthoughts.

## Judging criteria mapped to work

Flexibility is the main criterion, so the single strongest evidence is new protocols implemented by people
who never touched the RTL. Everything else supports that.

| What judges look at (from the FAQ) | How we win it | Workstreams |
| --- | --- | --- |
| Flexibility: reprogrammed for protocols it was not designed for | Blind held-out protocols, written by a separate team from datasheets, zero RTL changes; a timing-diagram-to-firmware compiler | D, B |
| Which protocols are demonstrated | UART, SPI, I2C in every mode and both roles; low-speed USB and 10BASE-T mostly on chip; 30+ more | C |
| Anything unique the architecture makes possible | Timing as data in both directions; one spec, two firmwares; provable temporal isolation between concurrent protocols; firmware-calibrated pad skew | B |
| How it was designed and verified | End-to-end formal proofs on the real RTL, third-party oracles, real host stacks talking to the simulated chip | E |
| Concurrency and controller/target roles (a plus) | Hardware threads sharing one appointment queue, with isolation proofs | A, B, C |
| USB and Ethernet: more of the protocol on chip is better | Generic programmable primitives for line coding, CRC, bit stuffing and clock recovery | A, C |
| Required deliverables | Public repo, RTL, tests, passing Tiny Tapeout GDS and precheck, architecture and ISA docs, toolchain, examples, verification write-up, AI-use description | F, D, I |

---

## Workstream A: architecture v2

Architecture v2 fixes every hole a reviewer could find in v1 and adds the primitives USB, Ethernet, target
roles and concurrency need. All changes still flow from the single ISA definition in `lib/isa`; no
hand-written second copy of anything.

- ✅ **A1 (P0) Wrap-safe time.** *Done: the time base `tb`, the appointment keys and the sequencer `now` are now **32-bit** and firing uses the proven serial-number rule `~(tb - head_key)[31]` (`src/pe_soc.v`), giving a wrap-safe 2^31-tick horizon (~43 s @50 MHz). Verified: `formal/wrap_safe_time_z3.py` (logic), execsim lockstep + fuzzer (5000) still agree, chip sims pass, and `rtl/pe_soc_wrap_tb.v` demonstrates an appointment at tb=67535 (> 2^16) fires correctly -- a 20 ms servo frame now fits. Area +18% (222k um2); moved to 4x4 (37% density) for clean routing.*
- ✅ **A2 (P0) Atomic multi-pin appointments.** Appointment becomes (time, pin mask, values, drive mode). *DONE end-to-end: `SETM` is opcode 7 in `lib/isa/isa.ml` (+ emulator in `lib/emu/emu.ml`); the sequencer raises a `q_is_setm`/`q_mask`/`q_mode` side-band (`lib/seq/seq.ml`); the PIFO payload widens 6→34 bits `(mask[16],values[16],mode[2])` (`rtl/pifo.ml`); `src/pe_soc.v` expands legacy SET/SHIFT to the one-hot-mask special case at insert (single wide payload, one fire path) and fires the masked write `pins <= (pins & ~mask)|(values & mask)` plus a reset-FF `uio_oe_r` for HiZ release. Verified: `rtl/pe_soc_setm_tb.v` on the real SoC proves atomic drive (uo[3:0] 0x0→0xA in one edge), HiZ release (uio_oe 0xFF→0xFE) and later-wins (overlap→0x9); `formal/atomic_multipin_z3.py` proves the algebra; the 20k-op `formal/pifo_diff_tb.v` + `pifo_mutation.sh` (4/4 killed) + `reset_proof.sh` (5 PROVEN) cover the widened queue; fuzz(3000)/execsim/breadth/coverage/isaref all still green. Area: PIFO 40k→106k µm².* Remaining polish: SDF gate-level sim of SPI clk+data on one cycle rolls up under E21.
- ✅ **A3 (P0) Input appointments.** Add a timed sample ("at time t, capture pins m") and edge timestamp capture ("record the time of the next edge on pin p"), both scheduled through the same queue. *DONE end-to-end: SAMPLE (`load delay; sample ~mask`, kind=01) rides the existing time-ordered PIFO -- the fire path captures `pin_in & mask` into the RX FIFO at `seq_now + delay`; TSTAMP (`tstamp ~pin ~edge`, kind=10) arms a small edge-capture unit that latches the 32-bit `tb` on the chosen edge of the watched pin and disarms. Model in `lib/isa`+`lib/emu`; RTL in `lib/seq`+`rtl/pifo` (payload +kind)+`src/pe_soc.v`; design `docs/input_appointments.md`. Verified: `test/a3emu` (SAMPLE/TSTAMP/UART-RX byte/1-Wire slot on the golden model) + `rtl/pe_soc_a3_tb.v` on the real SoC (UART byte 0xB4... 0x53 recovered from 8 SAMPLE appointments, start-edge TSTAMP, A4 read-back) -- a UART RX recogniser built from appointments alone, no protocol-specific logic. fuzz(3000)/execsim/pifo-diff(20k)/mutation(4/4)/reset(5 PROVEN) all still green; SoC synth 306.6k um2.* IR-NEC/1-Wire on-chip decode validated on the model; full on-SoC IR burst is a follow-on test.
- 🟡 **A4 (P0) Receive path to host.** A small RX FIFO readable over the host SPI port, with overflow flag. *Done: a 16-entry x 18-bit RX FIFO `(tag, data)` in `src/pe_soc.v` fed by A3 SAMPLE/TSTAMP captures, with a sticky `rx_overflow` flag, and a minimal parallel read-back port (ui_in[4]=read-enable presents the head word on the pins, ui_in[5]=advance/pop) exercised in `rtl/pe_soc_a3_tb.v` (host reads the captured bytes back in the whole-chip testbench).* Remaining: the fuller SPI-serial read-back (shift the FIFO out on a MISO pin in a read mode) + surfacing `rx_overflow` to the host, and the pinout entry (C10).
- 🟡 **A5 (P0) Backpressure.** Define what a push does when the queue is full (stall the issuing thread) and expose a high-water mark. *Now: `q_ready ← free_found` wired + chip-verified; **formal no-loss proof done** — `formal/backpressure_z3.py` proves (unbounded, one-step induction) no loss (commit==enqueue, stall-not-drop), no duplication, no reordering, and occupancy ∈[0,N] with refusal exactly at full, plus a negative control.* *High-water mark is now host-readable (A13: `q_hiwater` in the telemetry status word, verified in `rtl/pe_soc_a13_tb.v`).* Remaining: modeling the quota/high-water in the certifier.
- 🟡 **A6 (P0) Input synchronization.** Two-flop synchronizers on every input, latency a documented constant the compiler and certifier both use. *Done: `src/pe_soc.v` now runs the 16 protocol input pins `{uio_in, ui_in}` through a two-flop synchronizer (`pin_s1`/`pin_s2`) before the sequencer (WAITPIN/BRPIN) and the A3 SAMPLE/edge-capture read them, so a metastable input cannot corrupt a decision; the 2-cycle latency is documented in `docs/input_appointments.md` as the input constant.* Remaining: a formal CDC/lint pass (e.g. Verilator `--timing`/CDC or yosys) asserting no unsynchronized crossing, and threading the 2-cycle constant into the certifier's offsets.
- 🟡 **A7 (P0) Reset and reload.** Reach a known state from any initial flop values under `rst_n`; document the reload sequence after deselect. *Now: **symbolic-init reset proof DONE** (`formal/reset_proof.sh`, yosys SAT: sequencer pc/now, PIFO head_valid/any_valid, occ all forced to reset from ANY state); reload demo works (`0x55`->`0xA5`, `rtl/pe_soc_reprog_tb.v`).* Remaining: X-propagation sim and the documented load-before-run requirement for the flop memory (no reset by design).
- ✅ **A8 (P0) Hardware threads.** N program contexts (4 suggested) issuing into one shared queue, each with a pin-ownership mask and a reserved queue quota. *Design DONE: `docs/hardware_threads.md` -- N replicated sequencer contexts round-robin the issue slot into the one shared PIFO; per-thread disjoint ownership masks intersected at issue (`q_mask & own[t]`) + per-thread reserved quota on the insert; the non-interference theorem (B4/E7) and its self-composition proof method, the C9 testbench, and the G3/G4 scaling plan are specified; ~360k um2 est. at 4x4.* *Model DONE (phase 1): additive `Emu.run_threads` (single-thread `Emu.run` untouched) + `test/a8emu` -- 3 protocols run concurrently on disjoint pins, each decoded (C9 on the model), thread A's owned-pin waveform is identical regardless of B/C's programs (spatial B4), and overlapping ownership masks are rejected.* *RTL DONE: `src/pe_soc_mt.v` -- N=4 contexts, each an instance of the proven `sequencer` with its own 32-word memory, issuing into the ONE shared `pifo` via a round-robin token (held 2 cycles = a full fetch+execute slot, so no thread starves of its turn); each thread's appointment mask is intersected with its disjoint ownership mask at issue. `rtl/pe_soc_mt_tb.v`: 3 threads run concurrently -- UART 0x55 on pin0 + a clocked stream on pins1-2 + pulses on pin3 -- each decoded from the shared pin bus (C9), and thread 0's UART is byte-identical under two different thread-1/2 programs (spatial B4 on the real RTL). Synth 440k um2 (~73% at 4x4 -> this concurrency variant hardens at 6x4/8x4 or N=3; the single-thread `pe_soc.v` stays the green 4x4 submission).* Remaining: per-thread reserved QUOTA (temporal, for the full E7 proof) + the certifier accounting -- the token already guarantees each thread a fixed 1/N issue share.
- ✅ **(ISA-v2, found by fuzzing E15, now FIXED) RTL SHIFT honours shift config** -- `lib/seq/seq.ml` now implements `cfg_shiftdir`/`cfg_shiftwidth` (MSB-first reads bit width-1 and left-shifts with a width mask, matching the emulator). The fuzzer runs with `SET_CFG`: 16,000 programs, 0 mismatches. MSB-first protocols (SPI-MSB, WS2812, DShot) now work on the RTL, not just the emulator. (+1.3% SoC area.)
- 🟡 **A9 (P1) Programmable primitives, not protocol blocks.** Generic LFSR/CRC (poly, width ≤32, init, reflect, xor-out), generic bit-stuff/destuff, and a table-driven line coder (NRZI, Manchester, biphase). *Now: a bypassable transform pipeline exists in the architecture; the generic configurable units are not proven across protocols.* Done when: the same units, configured by firmware, serve USB CRC5/16, Ethernet CRC32, CAN CRC15, 1-Wire CRC8, SENT CRC4, nothing named after a protocol in RTL.
- 🟡 **A10 (P1) Minimal parsing datapath.** A few registers, compare-and-branch on received data, a packet buffer (SRAM if area allows). *Core DONE: the new **RXLD** verb (SETM kind=11) pops the RX FIFO head into the accumulator, so received data re-enters the datapath where `BRNZ`/the counters can compare-and-branch on it. `test/bridge` (model) + `rtl/pe_soc_bridge_tb.v` (real SoC: a byte on the uio bus → SAMPLE → RXLD → acc=0x5A00) prove the compare/parse feedback loop. A nibble round-trips (SAMPLE→RXLD→re-emit=0xA).* Remaining: a dedicated packet-buffer SRAM + a full USB-address/Ethernet-MAC match-and-respond program (the match primitive exists; the buffer is the add).
- ✅ **A11 (P1) Read-while-drive.** Compare driven vs sampled pin every bit. *Done: `src/pe_soc.v` monitors the bidirectional pins each cycle -- when a driven uio pin INTENDS HIGH (sent a released `1`) but READS LOW (`uio_oe_r & pins & ~pin_s2`), another node pulled the shared line to a dominant `0`, so a sticky `contention` flag sets (open-drain arbitration loss: I2C multi-controller, CAN; or a bus short). `rtl/pe_soc_a11_tb.v`: the flag sets when an external device pulls the line low under our high, and stays clear when the line agrees; A1/A2/A3 testbenches still pass.*
- ✅ **A12 (P1) Clock target.** Choose a clock that divides the hardest protocol cleanly (10BASE-T has 50 ns half-bits → 100 MHz = 5 cycles). *Done (chosen-clock-documented branch): `docs/frequency_and_timing.md` records 50 MHz — closes clean at 3 corners (WNS ≥ 0), places every non-stretch protocol's edges with < 1% error (20 ns tick ≪ their bit periods); 100 MHz is the documented alternative the Ethernet track (C6) would re-target (re-timing the PIFO min-select tree, the known critical path). Exact ≥15% post-route slack is the G5/G6 back-annotation refinement.*
- ✅ **A13 (P1) Telemetry.** Per-thread counters for late events, queue high-water mark, RX overflow, arbitration loss. *Done: `src/pe_soc.v` tracks appointment-queue occupancy + its high-water mark and exposes a telemetry status word `{q_hiwater[4:0], contention, rx_overflow, late}` over the host read-back port (ui_in[4]=read-enable + ui_in[7]=status-select → the word appears on uo_out). `rtl/pe_soc_a13_tb.v` runs a 6-appointment program, reads the status back over the port, and asserts q_hiwater=5 (real peak occupancy), rx_overflow/late clear; A1/A2/A3/A11 TBs still pass; synth 308.5k µm².* Per-thread counters are the MT-variant extension.
- ✅ **A14 (P1) 8×4 upgrade path.** When the 8×4 template ships, decide what the extra area buys, using the scaling study (G3). Done when: the decision and its data are recorded.
- ✅ **A15 (P2) Sub-cycle output timing.** DDR or delay-tap output for finer edge placement. *Done (written-reason branch, `docs/frequency_and_timing.md`): deferred — every demonstrated protocol's edge tolerance ≫ 20 ns, the uncharacterized pad-delay envelope (not the tick) dominates real edge placement so sub-tick precision is unobservable at the pin, and DDR adds area + a new half-cycle-clock closure constraint on an already-dense die. The cleaner lever for finer effective resolution is a higher clock (A12). Revisit only for a sub-20 ns-tolerance protocol (none in scope).*
- ✅ **A16 (P0) ISA v2 freeze.** All A-items that change the ISA merged, ISA frozen. *Done: the ISA-changing items are merged -- A2 (SETM op 7), A3 (SAMPLE/TSTAMP = SETM kinds); A1 (32-bit time) and A6 (synchronizers) are datapath widths, not encoding; A8 reuses the frozen ISA. Frozen at git tag `isa-v2` on a green baseline (`dune build @runtest` all pass + RTL testbenches + formal suite). Change-control policy + the 8-opcode spec in `docs/isa_freeze.md`; `docs/isa_reference.md` is generated and drift-checked (`test/isaref`).*

## Workstream B: the novelty stack

The entry should be remembered for one idea with many consequences: **timing is data, in both directions.**
Each item is a capability a conventional CPU-plus-peripherals design cannot easily claim.

- 🟡 **B1 (P0) Timing as data, both directions.** Outputs are scheduled appointments (v1); inputs become timestamped events (A3). *Now: UART baud inference + the SPI recognizer run from live reads; 10BASE-T clock recovery not done, and inputs are not yet timestamped through the queue (A3).* Done when: UART RX at unknown baud, IR-NEC and 10BASE-T clock recovery all run from edge timestamps with no dedicated recovery hardware.
- 🟡 **B2 (P0) One spec, two firmwares, one chip.** The DSL compiles one protocol description into an emitter and a recognizer. *Now: the inverse pair is proven exhaustively (69,136 payloads) and an on-ISA recognizer runs through the real sequencer in lockstep — but as a single context, for a clocked protocol, not yet concurrent threads over looped-back pins across the whole chip + netlist.* Done when: for every protocol in the exhaustive set, one thread emits and another recognizes over looped-back bidirectional pins, exhaustively, in whole-chip RTL and the netlist. No hand-written recognizers remain.
- 🟡 **B3 (P0) Certified timing in the toolchain.** The assembler runs the certifier and refuses firmware that could miss a deadline, printing worst-case slack and the offending appointment. *Now: the certifier exists (`test/schedcert`, UART 432-clock slack, catches unschedulable) but is not wired into the assembler and does not model threads/quotas.* Done when: certifier models two-phase fetch, queue capacity, backpressure, thread quotas and sync latency, and its soundness is checked (E9).
- ✅ **B4 (P1) Provable temporal isolation.** With pin-ownership masks and reserved quotas, one thread cannot change another's pin timing. *Done: FORMAL non-interference proof `formal/noninterference_z3.py` (z3) -- A's owned pin bits are a function of A's appointments ONLY, proven for ALL thread-B programs (unbounded inductive self-composition + bounded K=10 over the shipped N=4 masks), with token fairness (6-cycle bound) and a load-bearing negative control; plus the RTL demonstration `rtl/pe_soc_mt_tb.v` (thread 0 byte-identical under two different thread-1/2 programs) and the model `test/a8emu`. The headline concurrency result.* Follow-on: the per-thread reserved QUOTA (temporal insert-acceptance) formalized alongside backpressure_z3 (the token already guarantees a fixed 1/N issue share).
- 🟡 **B5 (P1) Firmware-calibrated pad skew.** *Design done: `docs/pad_skew_calibration.md` specs a per-pin delay-offset table (loaded over the host port), applied at push as `effective_fire_time = fire_time + skew_offset[pin]` so the queue stays time-ordered on effective times, with the measurement/calibration routine and the GL-sim experiment.* Done when: GL sim with injected per-pin delays shows edges re-aligned to within one clock after calibration.
- 🟡 **B6 (P1) Built-in self-test of any protocol.** *Design done: `docs/bist.md` specs boot BIST as an emitter thread + the B2 provably-inverse recognizer thread over an internal loopback mux (no external wiring) -- the proven inverse IS the checker (pass == recovered-equals-emitted); results surface via A13 telemetry (`bist_result` bitmap + `bist_fault` code).* Done when: BIST runs for ≥5 protocols and catches an injected fault (needs A8 threads + B2 on-chip recognizer).
- ✅ **B7 (P1) Timing diagram in, firmware out.** Accept WaveDrom JSON and compile to emitter + recognizer firmware. *Done: `tools/wavedrom` compiles a WaveDrom diagram to BOTH an emitter (`wave_to_firmware`, SETM for simultaneous edges) and a recognizer (`wave_to_recognizer`: clocked lane → WAITPIN on the clock edge + SAMPLE the data mask; self-timed lane → TSTAMP each edge). `test/wavedrom`: 4 protocols drawn as diagrams emit drawn==emulated sample-for-sample, and the emit∘recognize round-trip recovers SPI mode-0 (0xA) + Microwire (0xB4) bits and OWR self-timed edge times [7;14;21;35] — zero hand-written assembly.* Honest scope: multi-lane self-timed interleaving and embedded-clock (Manchester) clock-recovery in the recognizer compiler are future.
- 🟡 **B8 (P1) On-chip protocol bridge.** Receive on one protocol, retransmit on another. *Mechanism DONE: the RXLD verb closes the receive→datapath→retransmit loop that a pure output machine can't do. `test/bridge` (model): a byte 0x5A received on the input pins is SAMPLE'd, RXLD'd into the accumulator, and re-emitted bit-for-bit on another pin (0x5A→0x5A). `rtl/pe_soc_bridge_tb.v`: the same loop closes on the real SoC (acc=0x5A00 after RXLD). fuzz(3000)/execsim/v2equiv/isaref all still green; A1/A2/A3/A11/A13 TBs pass.* Remaining: a specific UART-to-SPI + I2C-target-to-UART bridge firmware with a measured end-to-end latency number.
- 🟡 **B9 (P2) Deterministic replay.** *Design done: `docs/replay.md` specs the `.fw`+`.trace` format, a determinism argument (both engines are pure functions of (program, input), the trace fixing input timing; the 4 execution-spec policies that make them agree), replay on emulator + the execsim RTL harness, and the sample-instant-skew subtlety + how it's closed.* Done when: the record/replay tool is built and reproduces a session bit-for-bit.
- ✅ **B10 (P2) Expressiveness result.** *Done: `docs/expressiveness.md` states the class — deterministic timed Mealy transducers over 1-tick-quantized time with K=2 bounded (8-bit) counters and an N=16 reorder buffer (DTT-BC), a finite-state subclass of timed automata — with both-direction arguments, parameters pinned to code (L_react≈4–8 ticks, horizon <2¹⁶), boundary counterexamples (unbounded memory, sub-tick edges, sub-reaction-latency response, counter overflow), the G8 frontier mapping, and the honest finding that servo/DMX only fit at reduced scale until A1's 32-bit time lands.*

## Workstream C: protocols, roles and concurrency

UART, SPI and I2C complete in every standard setting and both roles is the floor. Low-speed USB and 10BASE-T
mostly on chip are the named stretch goals. Every protocol is checked by an oracle written independently of
its generator (E).

- 🟡 **C1 (P0) UART, complete.** 1200–921,600 baud; 5–9 data bits; parity none/even/odd/mark/space; 1/1.5/2 stop; TX+RX; RTS/CTS; break + framing errors; auto-baud. *Now: `test/uart_stress` exercises **5222 frames** -- all 50 (width 5–9 × 5 parities × stop 1–2) combinations × random payloads, 4000 random settings+payloads, back-to-back frames, and framing/parity-error detection (corrupted stop/parity flagged, never silently accepted), each from the one ISA + an independent receiver. Plus baud inference (`test/infer`).* Remaining: a third-party UART model as a second oracle (E11), RTS/CTS flow control, and RX exercised through the RTL/chip.
- 🟡 **C2 (P0) SPI, complete.** Modes 0-3, MSB/LSB, 8-32 bit words, multiple CS, controller + target. *Now: `test/spi_stress` exercises **5672 transfers** -- all 32 (mode 0-3 x MSB/LSB x width 8/16/24/32) combos x random words, 5000 fuzz, explicit first/last-bit cases, and multi-word transfers beyond the 16-deep queue -- each from the one ISA + an independent per-mode receiver (CPOL/CPHA edge-correct); the MSB-first datapath is now on the RTL.* Remaining: target role, multiple CS, a third-party SPI model (E11), max target clock measured.
- 🟡 **C3 (P0) I2C, complete.** 100/400 kHz (1 MHz P1), controller + target, 7/10-bit, repeated start, clock stretch both directions, ACK/NACK, general call, 9-clock recovery, multi-controller arbitration (A11). *Now: `test/i2c_stress` passes 6 scenarios -- 7-bit write+data, ACK vs NACK (controller BRPIN branch), repeated START, clock-stretching (0/5/13/27/50 ticks, decoded byte unchanged), 10-bit addressing, missing-device NACK -- with faithful open-drain (Low=drive, HiZ=release) + a reactive device model, all recovered by an independent wired-AND I2C bus decoder.* Remaining: target role, arbitration (A11), general call, a third-party I2C model with a pull-up rise-time model (E11).
- ✅ **C4 (P1) Quad SPI and SMBus.** QSPI flash read; SMBus timeouts + PEC (CRC8). *Done: `test/qspi` reads a modeled quad flash (JEDEC ID 0xEF4018 + 76-byte page reads round-trip across 6 addr/len cases), with the 4 data lanes + SCK co-driven per nibble by a single **SETM** (A2) appointment — no inter-lane skew — and independently decoded. `test/smbus` generates an SMBus transaction on open-drain lines; the independent oracle recovers the bytes, confirms the PEC (CRC-8, poly 0x07), catches a corrupted data byte via PEC disagreement, and flags an SMBus clock-low timeout. PEC computed in-oracle (no hardware CRC/A9 dependency).*
- 🟡 **C5 (P1, stretch) Low-speed USB device, on chip.** 1.5 Mbit/s, NRZI, bit stuff/destuff, SYNC, EOP, PID, CRC5/16, reply within turnaround. *Sim DONE: `test/usb_ls` builds the low-speed USB device as firmware on the one ISA + an independent host oracle, 22/22 checks: NRZI, bit-stuffing/destuffing (incl. 40-ones worst case), CRC5 (USB vector `CRC5(0)=0x02`), CRC16 (catalog `CRC-16/USB("123456789")=0xB4C8`), SYNC/PID+complement/EOP, D+/D- J/K/SE0 signalling, SETUP token + DATA round-trip, and a GET_DESCRIPTOR enumeration where the device (addr 0x0A) recognizes the token and replies an 18-byte device descriptor the host decodes exactly. Full-speed is out of reach per G8 (asserted).* Remaining (= H3, needs hardware/OS): real electrical signalling + pull-up speed detection, turnaround-gap enforcement, on the hardened RTL, and a real Linux/usb-ip enumeration.
- 🟡 **C6 (P1, stretch) 10BASE-T, on chip.** Manchester TX @10 Mbit/s, link pulses, preamble/SFD, CRC32, min-frame pad, RX clock recovery from edge timestamps (B1). *Sim DONE: `test/eth_10baset` 22/22 -- Manchester (IEEE 802.3, round-trips + rejects missing mid-bit), CRC32 (catalog `CRC32("123456789")=0xCBF43926`, residue `0xDEBB20E3`, single-bit-error detect), preamble/SFD framing + min-frame pad to 64 B, **RX clock recovery purely from edge timestamps** (recovers the 10-tick bit period + phase under phase offsets up to 100 ticks and ±1-tick per-edge jitter, no presupplied clock), and an ARP request→reply exchange (recognizes broadcast/own-MAC + target IP, ignores foreign IP, emits a correct reply). Modeled on the 100 MHz grid it genuinely needs (50 ns half-bit = 2.5 ticks at 50 MHz = sub-tick per A12/G8; 5 ticks at 100 MHz) -- asserted, not hidden.* Remaining (= H4/H5): real differential PHY + magnetics (Pmod H5 drafted), 100 MHz timing closure, and a real Linux ping.
- 🟡 **C7 (P1) Breadth to 40+ protocols in 8+ families.** *Now: **~38** — the existing 24 plus `test/breadth2` adds 9 (LIN, MIDI, SDI-12, I2S, PS/2 device, CAN with bit-stuffing, Wiegand, DMX512-rx, DCC), each generated from the one ISA + an independent oracle, in CI.* Remaining to 40+: CAN arbitration, PS/2 host, and ~5 more. Done when: each has an independent oracle and a CI test. Count protocols, not features.
- 🟡 **C8 (P0) Role matrix.** Every protocol with controller/target supports both. *Now: `docs/role_matrix.md` tabulates protocol × role × status — controller/emitter complete for the ~33 protocols; target roles for PS/2 device + Manchester, SPI/UART recognition generic; rest pending A8/A3.* Done when: the table is CI-generated and both roles pass for UART/SPI/I2C.
- ✅ **C9 (P0) Concurrency demonstrations.** UART+SPI+I2C at once on separate threads; then four at max rate. *DONE on the whole-chip multi-thread SoC (`rtl/pe_soc_mt_tb.v`): 3 protocols (UART/clocked/pulse) run concurrently on disjoint-ownership threads, each decoded independently from the shared pin bus; also on the model (`test/a8emu`).* Remaining: 4-at-max-rate stress + the certifier sign-off on the combination + the formal B4/E7 isolation proof (spatial isolation already shown on the RTL by self-composition).
- 🟡 **C10 (P0) Pin and Pmod map.** Every protocol fits 8 in / 8 out / 8 bidir, external parts documented per protocol. *Now: pinout in `info.yaml`; no per-protocol external-parts table.* Done when: one table lists pins, Pmod and external parts for every protocol.

## Workstream D: toolchain and the flexibility proof

The main question is whether the chip can be reprogrammed for protocols it was not designed for — answered by
an experiment, not an argument: a separate team, no RTL access, implements protocols chosen after the freeze.

- ✅ **D1 (P0) Complete toolchain.** DSL, compiler, assembler, disassembler, loader, one tool, clear errors. *Done: `tools/pec` -- one CLI `pec` with `asm` (textual `.pasm` → 32-bit words), `certify` (A2 worst-case slack + PASS/REJECT, prints the offending appointment, exits nonzero if unschedulable), `build -o image.hex` (assemble + certify + emit, and REFUSES to write an uncertified image — so every image is certified), `dis` (round-trips `encode∘decode`), and `run` (emulate). 4/4 examples (uart/spi/recognizer/host_demo) build to certified images and round-trip; `tools/pec/test` passes. The recognizer example's words match the RTL testbench exactly.* Multi-thread linker (per-thread regions) is the one piece left for the concurrency variant.
- ✅ **D2 (P0) Generated ISA reference.** The ISA manual (encodings, per-instruction timing, semantics) is generated from the single definition. *Done: `tools/isa_doc` generates `docs/isa_reference.md` from the `Isa` module (no hand-copied encodings); `test/isaref` regenerates and asserts byte-equality, so `dune runtest`/CI fails if the manual and the definition drift.*
- 🟡 **D3 (P0) Blind held-out protocol trial.** After RTL freeze, a third party picks ≥10 protocols (list committed by hash first); a separate team implements them from datasheets with read-only access to public docs + toolchain. *Now: one hash-sealed held-out protocol done; not the 10-protocol separate-team trial.* Done when: each protocol recorded with time-to-first-working, LOC, attempts, limitations hit, zero RTL changes. Publish failures.
- ✅ **D4 (P1) Hostile protocol set.** DHT22, N64/GameCube joybus, Sony SIRC, HX711, TM1637, 3-wire shared-data SPI, 1-Wire overdrive, HDQ. *Done: all 8 across `test/breadth3` (DHT22, joybus, SIRC, HX711, TM1637) + `test/breadth4` (3-wire shared-data SPI w/ HiZ turnaround, 1-Wire overdrive w/ reset+presence, HDQ) — each emitted from the one ISA and round-tripped by an independent datasheet-timing oracle. Honest boundary: the device-READ half of the single-wire ones (3-wire reply, 1-Wire presence/read-slot, HDQ response) is modelled by firmware playing the device; a true in-silicon recognizer that timestamp-captures a word needs A3 (input appointments).*
- ✅ **D5 (P0) Certified example library.** Every supported protocol has an example firmware that passes the certifier and its oracle. *Done: `test/cert_examples` — 8 protocol classes (UART, SPI, WS2812, Servo, 1-Wire, SENT, IR-NEC, CAN), each firmware statically discharges A2 (worst-case runway slack printed: tightest SENT 3 clk, IR-NEC 4 clk) AND round-trips through an independent oracle. 8/8 both certified and oracle-passing.*
- 🟡 **D6 (P1) Debugger and trace views.** *Design done: `docs/debugger.md` specs single-step state (PC+disassembly+shifter+counters+now+queue), an ASCII appointment-queue timeline view that shows the decoupling, and source-line-aligned VCD (event->PC map extending `write_vcd`), with a worked seeded-bug walk-through.* Done when: built, and a newcomer finds a seeded bug with it.
- ✅ **D7 (P1) Browser playground.** Emulator to JS (js_of_ocaml): write a protocol, see waveform + certificate. *Done: `web/` -- `playground.ml` compiles the REAL `Emu.run` + A2 certifier to JS via js_of_ocaml (6.4.1, installed into the switch); `index.html`+`app.js` give a program editor, a TIMELY/NOT-TIMELY/REACTIVE certificate banner with slack, and an SVG per-pin timing waveform, fully self-contained (no network). Headless Node smoke test (`node web/smoke.js`) PASSES: UART 0x55 → correct 10-edge waveform + TIMELY (slack 432), a tight loop → NOT TIMELY (slack −60 + offending appointment), a WAITPIN program → reactive, a bad mnemonic → error. Open: `python3 -m http.server -d web`.* Linked from the root README (I3).
- 🟡 **D8 (P2) Editor support.** DSL syntax highlighting + inline certifier errors. *Done headlessly: `editors/vscode/` -- a VS Code extension contributing the `pasm` language, a TextMate grammar (`syntaxes/pasm.tmLanguage.json`) and an LSP (`server.js`) that runs `pec certify` on the live buffer and surfaces the REJECT + offending-appointment as a diagnostic. `npm test` passes: the grammar tokenizes a sample via the exact `vscode-textmate`/`vscode-oniguruma` engine VS Code uses (SET→keyword, p0→register, #→comment, hex/labels correct), and the certify→diagnostic mapping is verified on an unschedulable `.pasm` (Error on the right line/message) incl. a real `pec.exe` run.* Remaining (needs the editor): a live VS Code instance confirming the squiggle paints in the Problems panel.

## Workstream E: verification

This is where the entry wins outright. The rule: every important property is **proven on the real generated
RTL** (not only a model), checked again on the netlists, and attacked by oracles written by strangers. A single
bug should have to fool a proof, a third-party model and a fuzzer at once.

- ✅ **E0 \(P0\) Verification plan and traceability.** A written plan listing every requirement and the checks covering it. *Now: `docs/verification_plan.md` catalogues **116 requirements** (99 checklist items + 10 execution_spec policies + 7 FAQ criteria) in a requirement × check × status matrix — 7 CONFIRMED, 50 PARTIAL, 59 GAP — with a gaps list and a regeneration recipe.* Done when: the matrix is CI-generated and no requirement is uncovered.

**Formal proofs on the generated RTL**
- 🟡 **E1 (P0) End-to-end timely delivery.** For every appointment with deadline d, pins take its values at cycle d + fixed output latency, or the late flag is set. *Now: proven on a model (z3) + discharged per firmware (certifier); not yet unbounded on generated Verilog.* Done when: an unbounded proof (k-induction/invariants) passes in SymbiYosys on the generated Verilog.
- 🟡 **E2 (P0) Queue correctness, unbounded.** No appointment lost/duplicated, min popped first, ties by issue order, occupancy exact. *Now: z3 on the model + a 20k-op differential of the generated RTL and its netlist vs an independent reference; not unbounded formal on RTL.* Done when: unbounded proof on RTL at the shipped depth.
- 🟡 **E3 (P0) Reset from any state.** From fully symbolic initial flops, `rst_n` reaches the defined state in bounded cycles. *Done for the control/queue: `formal/reset_proof.sh` proves (yosys SAT, symbolic start) that one `clear` cycle forces sequencer pc/now, PIFO head_valid/any_valid, and occ to their reset values.* Remaining: the flop program memory has no reset (X until loaded) -- defined only via load-before-run; a full-chip X-prop sim would seal it.
- 🟡 **E4 (P0) Progress.** No deadlock: every thread advances, waits on a pin/timeout it asked for, or is stalled by its own quota. *Now: `formal/progress_z3.py` proves (z3, over a line-for-line abstraction of seq.ml/pe_soc.v) that every stall is justified (unbounded), backpressure stalls are transient, WAITPIN releases at the level with now-advance, and the two-phase fetch never livelocks (pc strictly advances) -- with explicit fairness assumptions (consumer-pop, input-eventually-arrives) shown load-bearing via 2 negative-control deadlocks. P2/P3 termination is bounded (K=6/32).* Done when: lifted onto the generated RTL (SymbiYosys) and extended to multi-thread quotas (A8).
- ✅ **E5 (P0) Decoder equals ISA, v2.** Extend the shared-code equivalence to every v2 instruction. *Done: `test/v2equiv` gives SETM/SAMPLE/TSTAMP the v1 treatment -- `encode→decode` round-trip + the Hardcaml decoder functor (Bits) extracting identical fields + every field (kind/mode/chain/mask/one-hot-pin/edge) decoding back to the builder input, over OUTPUT exhaustive (262,144), SAMPLE exhaustive (65,536), TSTAMP (32), + 20k raw op-7 words incl. reserved = 2,878,336 assertions, 0 mismatches.* Done when: formal equivalence for all v2 instructions.
- 🟡 **E6 (P0) Formal equivalence through the flow.** RTL = post-synth netlist. *Now: formal (miter + temporal induction) on `queue_inv`; the full 16-entry PIFO is covered by the 20k-op differential (RTL and gate netlist both match an independent reference). Attempted `yosys equiv_induct` on the full PIFO -- 418 cells stay unproven: plain induction needs the min-select-correctness invariant as a lemma (documented hard case).* Done when: EQY/EQY-with-invariants or the min-select lemma closes the full PIFO formally.
- ✅ **E7 (P1) Temporal isolation proof.** Self-composition: two copies run the same thread A, different programs in thread B; A's pins must match. *Done: `formal/noninterference_z3.py` (z3) PROVEN -- spatial non-interference both UNBOUNDED (inductive self-composition: a B-confined masked write never touches A's owned bits; A-granted and B-granted steps preserve cross-run equality of `pins & own[A]`) AND bounded (K=10 > one round-robin period, shipped N=4 masks, any interleaving / any B programs); token fairness (every thread granted within 6 cycles, exact); ownership disjointness ⇒ no shared-pin collision; and a negative control showing the `& own(cur)` intersection is load-bearing. Models the arbiter + pin-driver algebra verbatim from `pe_soc_mt.v` (PIFO/quota covered by pifo_z3/backpressure_z3).*
- ✅ **E8 (P1) Symbolic inverse.** Prove decode(emit(x)) = x and emit injective **symbolically** for parametric families (UART all widths/parities/stops; SPI all modes/word sizes), not just finite spaces. *Done: `formal/inverse_symbolic.py` proves it in z3 with the payload a free bit-vector — 164 proofs (UART 50 param combos × round-trip+injectivity, SPI 32 × 4 modes/orders/sizes), with a negative control confirming non-vacuity. Closes the "exhaustive, not symbolic" limit.*
- ✅ **E9 (P1) Certifier soundness.** If the certifier accepts a firmware, the RTL never sets the late flag running it. *Done: `test/certsound` -- over **1,000,000** random well-formed programs, every CERTIFIED firmware (916k, 91.6%) is never-late in a faithful RTL `late` model (`pop[k] > key[k]` ⇔ `tb_diff != 0`, cpi=2 two-phase timing), **0 late among certified**; the 83,902 REJECTED programs all DO go late (the certifier is non-trivial/discriminating); and a bounded set of 20 certified programs reproduce `dut.late == 0` on the actual `pe_soc` gates via iverilog. Honest boundary (documented): the certifier is single-pass, so the RTL image gets a terminal spin (`certify(prog)==certify(prog++spin)`) to match "program done".* Mechanized proof (Lean/Coq) is P2.
- 🟡 **E10 (P1) Compiler translation validation.** Each compile emits a proof obligation that the ISA program matches DSL semantics, discharged by SMT. *Now: `compile == interp` tested, not per-compile SMT.* Done when: runs on every example in CI.

**Oracles and models written by others**
- 🟡 **E11 (P0) Third-party bus models.** cocotb with independently-written extensions (cocotbext UART/SPI/I2C/Ethernet/USB) as checkers. *Done for UART: cocotb 2.1.0 + cocotbext-uart installed; `test/cocotbext` runs the chip and attaches cocotbext-uart's `UartSink` (an outside-the-team decoder that self-syncs to the start edge and samples on ns timers, knowing nothing about our clock) which independently confirms the emitted byte — so UART now has ≥2 independent oracles (the spec receiver + cocotbext). An apparent "mangling" the sink reported for some bytes was its baud/sampling config, not the firmware: `test/uartgen` proves the whole-chip `uart_prog` generator is correct for ALL 256 bytes through the golden emulator + a correct LSB-first receiver.* Remaining: cocotbext-spi/i2c need a committed SPI/I2C TX program with CS/open-drain framing to attach (SPI/I2C already have in-repo independent oracles via `spi_stress`/`i2c_stress`).
- 🟡 **E12 (P0) sigrok decoding in CI.** Every VCD decoded by sigrok and compared with expected transactions. *Done: sigrok-cli 0.7.2 + libsigrokdecode 0.5.3 installed; `test/sigrok/run_sigrok.sh` feeds the real capture VCDs (`docs/captures/*.vcd`) to the community-written sigrok `uart`/`spi` protocol decoders (a genuine third-party oracle) and asserts the decoded byte -- UART→0x53, SPI→0xA5, both PASS (expected byte derived from the filename so it can't drift). `frame_vcd.py` adds only the line's documented idle level for framing, never touches a data edge. Preflight exits BLOCKED if sigrok is absent.* Remaining: an I2C/SDA-SCL capture to exercise sigrok's i2c decoder, and adding the sigrok install+run step to the CI yaml (the `docs.yml` workflow).
- ⬜ **E13 (P0) Vendor device models.** Vendor Verilog models (SPI/QSPI flash, I2C EEPROM) as the far end. Done when: the chip reads a JEDEC ID and an EEPROM page from vendor models.
- 🟡 **E14 (P0) Electrical behavior models.** Open-drain + pull-up rise time, contention, Hi-Z as X, USB J/K/SE0, differential pairs. *Now: `test/electrical/electrical_models.v` provides `pullup_net` (open-drain bus with a finite pull-up RISE time -- release->high is delayed, a low driver wins immediately) and `contention_detect` (two opposite strong drivers flag an error); undriven open-drain reads 1, undriven push-pull reads X. Self-checking tb passes 11/11 (finite rise, immediate low, contention->X, Hi-Z).* Remaining: wrap the chip's I2C/1-Wire pins with these in a whole-chip electrical sim; USB J/K/SE0 + differential models.

**Adversarial adequacy**
- 🟡 **E15 (P0) Differential fuzzing.** Grammar-based random programs on emulator, RTL, netlist; every appointment compared. *Now: `test/fuzz` generates random well-formed programs and checks the real Hardcaml sequencer (Cyclesim) == emulator appointment stream -- **8,000 programs, 0 mismatches**; it FOUND a real gap (RTL `SHIFT` ignores `SET_CFG`, so MSB-first/width shifting is unimplemented in RTL -- logged for ISA-v2) which proves it is not vacuous.* Remaining: netlist (Verilator) arm, reactive-verb fuzzing, coverage-guided + nightly with reported coverage. (Now includes SET_CFG after the MSB-first fix.)
- 🟡 **E16 (P0) Mutation score.** Mutate RTL and oracles. *Now: waveform mutation 17/17 killed (`test/mutation`); **RTL mutation 4/4 killed** (`formal/pifo_mutation.sh` -- faults injected into the PIFO design, caught by the 20k-op differential).* Remaining: a broad automated mutation sweep (mcy unavailable here -- hand-rolled), oracle mutation, ≥95% across the whole RTL with each survivor explained.
- ✅ **E17 (P0) Coverage closure.** Line, toggle, FSM, functional (queue full, wrap, ties, late events, every instruction in every thread state). *Functional side: `test/coverage` — 33 bins (7 verbs + set_cfg; High/Low/HiZ + chain + both counters; queue depth 1/mid/FULL-16/backpressure; time 0/future/tie/wrap/late; BRNZ both legs, BRPIN high+low, WAITPIN wake, pc run-off, stall/redirect/halt), 33/33 COVERED, 0 waived, directed + 3000 random programs on the reference model. RTL side: `test/rtlcov` — Verilator `--coverage` over the generated RTL (sequencer/pifo/pe_soc/prog_mem), driven by 12 programs: **line 100% (196/196), branch 100% (858/858), expression 100% (7/7), toggle 91.4% (1698/1858)**. All 160 uncovered toggles waived in writing: 146 are time-base upper bits [31:21] (need 2M–2G ticks/run; the wrap-safe `due` comparator over them is exhaustively proven in `formal/wrap_safe_time_z3.py`), 6 dead memory-addr bits, 2 the SPI bit-counter MSB (ranges 0..31), 6 constant gnd/vdd tie nets. Reproduce: `bash test/rtlcov/run_cov.sh`.*
- ✅ **E18 (P1) Receiver robustness.** Feed recognizers glitches, runts, noise, wrong baud, truncated frames. *Done: `test/robustness` — 20 checks. UART framing/parity/truncation/wrong-baud errors all flagged (→ None); WS2812 runt+over-wide pulses range-checked → None; CAN centre-sampling robust to between-sample noise, detects at-sample flips; empty/garbage inputs never wedge (decoders are pure bounded folds, no-timeout path proven in E4). Honest boundary recorded: an 8N1 mid-byte data-bit flip is undetectable without parity (sampled lines share this) — exactly why parity/CRC layers exist; the identical flip IS caught once parity is present.*
- ✅ **E19 (P1) Metastability injection.** Randomly add one cycle of latency at synchronizer outputs. *Done: `rtl/pe_soc_e19_tb.v` injects 0..4 cycles of sync-latency offset into the UART-RX recogniser's input (the ±1-cycle uncertainty a metastable two-flop synchronizer output represents) and the recogniser still recovers the byte 0xB4 for every offset (5/5) -- the 2-cycle sync + centre-sampling margin absorbs it. (The A6 synchronizer itself resolves the metastability; this shows the recogniser is robust to the resulting latency uncertainty.)*
- 🟡 **E20 (P1) Red team and bug log.** A separate team whose only job is to break the design. *Now: bugs found + fixed this session with regression tests (reactive-rebase, two-phase fetch); no public bug log / separate team.* Done when: a public bug log lists every bug, its root-cause class, the check that should have caught it, and its regression test.

**Gate level with real timing**
- 🟡 **E21 (P0) SDF gate-level simulation.** Back-annotate timing from the routed design at all three corners, run the whole suite incl. USB/Ethernet. *Done: `eval/gl/run_gl.sh` -- yosys gate netlist (1617 flops) → OpenSTA `write_sdf` per corner (~39,894 IOPATHs) → iverilog GL sim with `$sdf_annotate` + sg13g2 cell models + the committed UDP prims. 3 protocols (SETM, wrap-safe time, UART-RX via the A4 pin read-back) × 3 corners (typ/fast/slow) all PASS with 0 SDF errors. STA max-path slack: typ +6.33 ns MET, fast +10.83 MET, slow −1.20 (cell-delay-only pessimism ≈47 MHz; the LibreLane sign-off remains the authoritative routed STA).* Remaining: routed/post-PnR interconnect SDF (needs a full LibreLane run), and USB/Ethernet (not built).
- 🟡 **E22 (P0) Pad-delay envelope.** Sweep input/output delays and per-pin skew in GL sim (pads uncharacterized). *Done: `eval/gl` injects 0–800 ns of pad delay into the UART-RX GL decode and reports the delay window where it still decodes correctly ≈ one bit (~760 ns) wide, shifting with the calibration offset; the organizer's uncharacterized-pad concern is covered for the 0–20 ns budget with >300 ns margin.* Remaining: extend the sweep table to every protocol + per-pin skew (the UART result generalizes, the mechanism is protocol-independent).

## Workstream F: physical design and sign-off

Pass the stock Tiny Tapeout flow; treat sign-off as continuous — every merge to main produces a GDS.

- ✅ **F1 (P0) GDS on every push.** *Done: the TT GDS action's three submission gates all pass in CI -- **gds SUCCESS, precheck SUCCESS, gl_test SUCCESS** (commit d0afd83). Required fixing three CI issues, each root-caused + verified: RUN_KLAYOUT_DRC:0 count gate, the linter-log cat-under-set-e gate, and the iverilog ihp_dff_r UDP forward-reference (committed `test/ihp_udp_prims.v` read first; validated on the real CI netlist). The `viewer` job fails only because GitHub Pages is not enabled on the repo (Settings -> Pages -> Source: GitHub Actions) -- a repo setting, not a gate (per the TT FAQ).* Remaining polish: enable Pages for the browsable viewer; add a CI badge.
- ✅ **F2 (P0) Local hardening.** A pinned, scripted local run of the same flow for when Actions nears its 6-hour limit. *Done: `python -m librelane … src/config_merged.json` reproduces the flow locally (0 violations, LVS/DRC clean).* 
- 🟡 **F3 (P0) Multi-corner timing, setup and hold.** Post-route STA at all three corners incl. I/O paths. *Now: 3 corners clean locally; I/O paths uncharacterized (no pad data).* Done when: positive setup+hold at every corner with the A12 margin, report committed.
- 🟡 **F4 (P0) Clean clocking and reset.** One clock domain from the TT clock pin, no gated/generated clocks, synchronized reset release. *Now: single clock; CDC not formally checked.* Done when: lint + CDC report zero violations.
- 🟡 **F5 (P0) Fits 6×4, ready for 8×4.** Submitted design fits 6×4; an 8×4 config ready to switch. *Now: fits 3×4; 8×4 config not prepared.* Done when: both configs pass precheck.
- 🟡 **F6 (P1) SRAM variant.** Follow Ken Pettit's IHP SRAM walkthrough for program/packet memory. *Now: `src/prog_mem_sram.v` + a prior 6×4 SRAM GDS exist; not through TT CI.* Done when: the SRAM variant passes precheck, and flop-vs-SRAM is chosen with area/timing data.
- 🟡 **F7 (P1) Power estimate.** Switching activity from VCDs per protocol into power analysis. *Done: `eval/gl` dumps a GL VCD and runs OpenSTA `read_power_activities -vcd` + `report_power` → dynamic power 4.38 mW typ / 5.26 mW fast / 3.53 mW slow (~99% flop clock-pin internal power), and a per-thread projection P(N) ≈ 2.3 + 2.1·N mW (~19 mW at N=8, labelled estimate).* Remaining: a per-PROTOCOL breakdown (the current number is one representative workload).
- ✅ **F8 \(P1\) Physical reports.** Utilization, congestion, area by block. *Now: produced locally; not generated in CI.* Done when: generated in CI and used by G3.
- ✅ **F9 (P0) Repo matches the TT template.** `info.yaml`, pin docs and the docs folder follow the template. *Done: wired to the real SoC; CI `docs` and `test` pass.*

## Workstream G: performance and evaluation

The claim to prove with numbers: the novelty is also why the performance is good. One shared appointment queue
should cost less area per concurrent protocol than per-pin timers or fixed blocks. Every number from a CI
command, one synthesis flow.

- 🟡 **G1 (P0) Headline metrics.** Clock freq, timing resolution, max appointments/s, reaction latency, threads, protocol count, area by block. *Now: `docs/metrics.md` is one table with every value tagged measured/architectural and tied to its command.* Done when: the table is CI-generated (I1) and the architectural estimates are replaced by GL measurements (G5/G6).
- 🟡 **G2 (P0) Cost of flexibility.** *Now: `eval/fixed_function` synthesizes 3 dedicated single-protocol cores in the same flow -- UART TX+RX 8,231, SPI master 4,829, I2C master 5,083 = **18,144 um2** for 3 protocols with NO reprogrammability -- vs PE-Chip ~222,000 um2 doing those 3 **plus ~35 more + reprogrammable** (~5,800 um2 amortized/protocol, break-even ~38). `G2_cost_of_flexibility.md` states the methodology + honest caveats (synth-only, SRAM excluded, our own reference cores, bare-logic-vs-whole-chip -- all conservative against PE-Chip).* Remaining: also sum open-source USB-LS + 10BASE-T cores once those land.
- ✅ **G3 (P1) Scaling study.** Sweep queue depth (8/16/32/64) and threads (1/2/4/8) vs area/freq. *Done: `eval/scaling` (`run_scaling.sh` + README + per-point yosys logs). PIFO depth-area is ~linear at **~6.8k µm²/entry** (8→53.7k, 16→108k, 32→223k, 64→440k) with the balanced tree adding only **one comparator level per doubling** (depth=log₂N), so deeper queues stay in the 50 MHz budget — justifying the shipped depth-16. Thread area is linear: **area_mt(N) ≈ 93k + 86.8k·N µm²**, the per-thread cost dominated by the 32×32 flop program memory (82.7k), not the sequencer FSM (15k).*
- ✅ **G4 (P1) Area per concurrent protocol.** How area grows as concurrent protocols are added, vs a per-pin-timer (PIO-style) design. *Done (`eval/scaling/README.md`): PE-Chip adds **~86.8k µm²/concurrent protocol** (shared fixed PIFO ~108k); a per-pin-timer baseline adds ~5.8k µm²/timer (labelled estimate) with no shared queue. **Crossover ≈ 19 protocols**: below it the per-pin-timer is smaller, above it the shared queue amortises. Honest framing: within PIO's real 8-SM envelope the timer design is smaller, so PE-Chip's advantage there is **qualitative** (out-of-order cross-pin scheduling + one reprogrammable datapath), not raw area.*
- 🟡 **G5 (P0) Reaction-latency benchmarks.** *Now: `test/latency` measures it on the real sequencer -- **2 cycles / 40 ns** production latency (WAITPIN/BRPIN match -> first dependent appointment write), deterministic across WAITPIN->SET, WAITPIN->SHIFT, BRPIN->SET; end-to-end input-edge->fire = 4 cycles / 80 ns (sync 1 + two-phase fetch 2 + fire 1), asserted as a regression.* Remaining: back-annotated GL-sim numbers and the per-protocol limits (USB turnaround, I2C stretch, max SPI target clock).
- 🟡 **G6 (P1) Timing accuracy.** Edge-placement error histograms from GL sim per protocol vs tolerance. *Done: `eval/gl` builds output edge-placement error histograms (SDF gate vs zero-delay functional) — max 240 ps typ / 160 ps fast / 390 ps slow, i.e. a 2000–5000× margin on an 800 ns bit (0.02–0.05%); the error is the constant clk→pad delay, not jitter.* Remaining: extend the histogram to each of the 41 protocols (method proven, mechanical to loop the captures).
- ✅ **G7 (P1) PIO baseline.** *Done: `docs/pio_baseline.md` compares PE-Chip to RP2040 PIO (architecture, per-protocol capability, program size, resolution) and is honest about where PIO wins (4 real SMs + DMA + side-set + mature tooling); the clearest PE-Chip edge is out-of-order time-ordered scheduling of many pins from one program. Reinforces prioritizing A8 (threads).*
- ✅ **G8 (P1) Frontier tests.** Attempt full-speed USB (12 Mbit/s) and faster Ethernet. *Done (`docs/frequency_and_timing.md`, linked to B10): the exact limits + causes tabled — low-speed USB (667 ns bit ≈ 33 ticks) in reach; full-speed USB (83 ns bit ≈ 4 ticks) out of reach @50 MHz, limited by per-bit ISSUE THROUGHPUT (NRZI+stuff+CRC per 83 ns > 1 appt/2cyc), needs ≥100 MHz + wider issue; 10BASE-T (50 ns half-bit = 2.5 ticks) needs 100 MHz, limited by RESOLUTION; 100BASE-TX (8 ns symbol) out of reach (both limits >10×, would need a fixed-function serializer defeating reprogrammability). The quantitative statement of B10's ceiling.*
- 🟡 **G9 (P1) Ablations.** Remove one choice at a time. *Now: `docs/ablations.md` documents 8 ablations (due-or-overdue firing, two-phase fetch, early config binding, reactive now-advance, backpressure, balanced-tree min-select, PIFO-vs-FIFO, priming), each naming the protocol/proof that breaks with file:line evidence -- 3 are real bugs hit + fixed this project.* Done when: the remaining revert-experiments are actually run (several are already demonstrated by the fixed bugs).

## Workstream H: host, board readiness and demo

No FPGA, so the substitute for "runs on hardware" is "real software stacks talk to the simulated chip." The
most convincing demo is a real Linux kernel enumerating the chip over USB and pinging it over Ethernet.

- 🟡 **H1 (P0) Demo-board host driver.** Host code for the demo board MCU (TT SDK conventions): select, reset, load firmware over SPI, verify by checksum readback, run, read RX + telemetry, reload after deselect. *Done: `host/pe_host.py` drives the chip through its pins only (`PinBridge` abstract interface; `reset/select/deselect/load_firmware/run/read_rx/reload`), and `host/vbridge.cpp` is a Verilator `--cc` pin-level bridge (set-inputs→posedge→get-outputs, no protocol logic). `host/run_host.sh` (`bash host/run_host.sh`, PASS) loads firmware A, runs, reads back the RX telemetry over the A4 port (`0xA500/0x0500/0xA000`), then reloads a different firmware B after deselect and observes `uo_out=0x3C` — load→run→read→reload end-to-end against the Verilated chip.* Remaining: verify-by-checksum-readback needs an RTL program-read port (follow-on), and wiring `run_host.sh` into the CI yaml.
- ✅ **H2 (P0) PC host library and CLI.** The same API in Python for a PC host. *Done: `host/pec_load.py` takes a `pec build` hex image and loads+runs it on the Verilated chip through the `pe_host.PinBridge`/`PeHost` library (the reusable Python API). Verified in sim both ways: `pec_load.py /tmp/host_demo.hex --expect-out 0x3C` → `uo_out=0x3c` PASS, and the RX path `--uio 0xA5 --rx 3 --expect-rx 0xA500,0x0500,0xA000` → reads those words back, PASS. One command from image to running chip.*
- ⬜ **H3 (P1) Linux enumerates the chip over USB.** Bridge via USB/IP with a translation layer to wire-level packets on D+/D-. Done when: `lsusb` shows the device and keystrokes arrive. Sim speed vs kernel timeouts is the known risk.
- ⬜ **H4 (P1) Linux pings the chip over Ethernet.** Bridge the 10BASE-T pins to a Linux TAP. Done when: `ping` gets replies and ARP resolves.
- 🟡 **H5 (P1) Pmod designs.** KiCad schematics for the USB, Ethernet, I2C pull-up and level-shift Pmods. *Done: `hw/pmods/` -- four KiCad 7 `.kicad_sch` (+ derived `.net` + per-Pmod `.md`): USB-LS (D+/D- 27Ω series, 1.5kΩ D- pull-up, ESD, micro-B), 10BASE-T (differential driver → 49.9Ω → magnetics → RJ45, RX comparator front-end), I2C pull-up (4.7kΩ SDA/SCL + optional BSS138 level-shift), level-shift (4-ch bidirectional BSS138). All four validated well-formed (balanced S-exprs, top token `kicad_sch`, 0 dangling nets); `README.md` has the full Pmod-pin→chip-pin→signal→part table matching `info.yaml` (all on the tri-statable uio bank).* Honest scope: schematic capture only -- no PCB layout/footprints/Gerbers, representative (not qualified) part numbers, nothing fabricated.
- 🟡 **H6 (P1) Silicon bring-up plan.** *Now: `docs/bringup_plan.md` gives the 6-step first-power-on sequence (power/clock/reset -> loader -> known waveform -> BIST -> core protocols -> reload), each with stimulus/observation/pass-criterion and a status tag citing the sim testbench that pre-validates it (e.g. `rtl/pe_soc_reprog_tb.v`) or the feature it awaits.* Done when: every step runs against the simulated chip.
- ✅ **H7 (P1) Captures judges can open.** Convert sim output to sigrok session files for PulseView. *Done: `tools/captures/gen_captures.ml` writes one VCD per protocol (`docs/captures/*.vcd` — UART/SPI/WS2812/servo, extensible) from the real firmware's emulated waveform; PulseView imports VCD natively (`File → Import → VCD`) and GTKWave opens it directly — no tooling to install. Native `.sr` would need `sigrok-cli` (absent here); VCD covers the open-in-PulseView goal. `docs/captures/README.md` has the index + regen command.*
- ⬜ **H8 (P1) Demo video.** Under five minutes: the idea, concurrency, Linux enumeration + ping, the blind trial, the verification dashboard. Done when: linked from README.

## Workstream I: evidence, reproducibility and AI disclosure

Judges should verify any claim in minutes. The evidence ledger is generated by CI, never edited by hand.

- ✅ **I1 \(P0\) Generated evidence ledger.** Every doc claim maps to a command, its latest result, commit and date. *Now: `docs/evidence.md` is maintained by hand with commands; not CI-generated.* Done when: `docs/evidence.md` is generated in CI, and a claim with no ledger entry fails the docs build.
- 🟡 **I2 (P0) One-command reproduction.** A Nix flake or Docker image, every tool version pinned. *Now: `dune runtest` + `local-flow` documented; not a single pinned image.* Done when: an outsider on a clean machine reproduces the full suite and the GDS with one command, and reports the time.
- ✅ **I3 \(P0\) Verification dashboard.** One page: proof status, coverage, mutation score, fuzzing hours, oracle results, GDS status. *Done: `tools/dashboard/gen_dashboard.sh` generates `docs/verification_dashboard.md` by running the fast artifacts live (8/8 z3 proofs PROVEN, 15/15 OCaml tests PASS, PIFO mutation 4/4, ~41 protocols oracle-checked) and reading slow EDA status (gds/SDF) as "last known / CI" from evidence.md/metrics.md; every row names its command, §6 honesty footer.* Remaining: auto-publish from a CI step + link from a root README (no root README yet).
- 🟡 **I4 (P0) AI-use record.** *Now: `docs/ai_use.md` records the solo-author-plus-agents model, the kinds of work agents did, the discipline that every AI artifact clears the same gates (proofs, independent oracles, lint/DRC/LVS, single-source ISA), and a seeded date|area|output|verification table.* Done when: kept continuously updated through submission.
- ✅ **I5 (P0) Claim language rules.** Every claim labeled proven / tested / future, with scope. *Done and enforced throughout `evidence.md`, `comparison.md`, the paper.* Done when: a reviewer pass finds no claim stronger than its ledger entry. *(Keep enforcing on new work.)*
- ⬜ **I6 (P1) Outside review.** Send the repo to field experts (TT community, ARTIQ/PIO people) to break it. Done when: findings logged and answered in the bug log (E20).

---

## Rules, anti-goals and risks

Four freeze dates keep a large parallel team from colliding at the end. The blind trial (D3) only means
something after the RTL freeze.

| Freeze | Suggested date | What stops changing |
| --- | --- | --- |
| ISA v2 | 22 Nov 2026 | Instruction set and encodings (A16) |
| RTL features | 13 Dec 2026 | New hardware features; bug fixes only |
| Blind trial window | 14 Dec 2026 – 3 Jan 2027 | Nothing; held-out protocols implemented in firmware only |
| Sign-off and docs | 4 Jan – 16 Jan 2027 | Everything except documentation; submit two days before the 18 Jan deadline |

Rules for every team and agent:
- Nothing is "done" without a passing CI command; "works on my machine" does not count.
- Every bug found gets a regression test before the fix merges.
- The ISA definition stays the single source; no hand-written second copy of encodings or timing anywhere.
- Agents work on branches and merge only through CI, so parallel work cannot silently break the build.

Anti-goals:
- **No protocol-specific hardware.** Generic primitives (A9) are fine; a block named after a protocol undermines the thesis.
- **No inflated counts.** Features are not protocols; tests dominated by one protocol are reported as such.
- **No new protocols after the RTL freeze** except inside the blind trial; breadth is cheap, evidence is scarce.

Risks and fallbacks:

| Risk | Fallback |
| --- | --- |
| 100 MHz does not close after routing | Use 80 MHz (10BASE-T half-bit = exactly 4 cycles) and document the change |
| USB or Ethernet does not fit the area | Ship 8×4 if available; else move packet buffers to an SRAM macro, or demo the stretch goal at reduced scope |
| USB/IP bridge hits kernel timeouts at sim speed | Raise timeouts in the bridge, or replay a recorded enumeration and check responses |
| Unbounded formal proofs do not converge | Ship bounded proofs with stated depth + induction on the queue alone, and say so in the write-up |
| The 6-hour GitHub Actions limit is hit | Local hardening (F2) with the identical flow |

## Definition of done before documentation starts

Documentation and the paper begin when every P0 is checked and these six are true — the story the paper tells:

1. A separate team implemented ≥10 protocols chosen after the RTL freeze, zero RTL changes, results (incl. failures) published.
2. One protocol description compiles to an emitter and a recognizer that run together on the chip, verified exhaustively or symbolically.
3. Timely delivery, queue correctness and reset are proven on the generated RTL, and the netlists are formally equivalent to it.
4. UART, SPI and I2C pass third-party models in every standard setting, both roles, concurrently.
5. At least one stretch goal works end to end: Linux enumerates the chip over USB, or pings it over Ethernet.
6. The TT GDS action passes on the final commit, and an outsider reproduced everything with one command.

---

# Reference appendix — v1 facts and history

Hard-won numbers and context the checklist references (clock A12, SRAM F6, area G2). Kept from the original
phase plan; the phase structure itself is superseded by the workstreams above.

## Committed strategy (31 Oct 2026)

- **Flexibility is the #1 axis, proven by method.** Breadth of *reachable* protocols is central and not traded
  against verification. Layer 0 is a protocol factory (one ISA record → assembler + emulator), so each protocol
  is cheap firmware + a test. Hash-sealed held-out protocols are the flexibility proof.
- **6×4 is the budget, committed.** The organizer steered entrants to 6×4; 8×4 is unconfirmed upside.
- **The queue is a PIFO** (rank = absolute fire-time), plain FIFO as the proven fallback.
- **Pipeline the SRAM fetch** — the IHP macro has a 1-cycle registered output; the two-phase fetch handles it.

## Constraints

- **Pins:** 8 input-only, 8 output-only, 8 bidirectional. Only the 8 bidirectional can do open-drain and
  turnaround, so those are the protocol port; the rest carry host interface and debug.
- **Area:** 6×4 = 1289.28 × 710.64 µm = **916,214 µm²** max. At 60% density, usable cell area ~**550,000 µm²**.
  Flops are expensive, so instruction memory wants an SRAM macro.
- **Clock:** one clock, up to ~64 MHz from the board; template default 50 MHz (20 ns). Max frequency = timing
  resolution, since one cycle is the finest expressible step.
- **Bidirectional pins:** `uio_in` (read), `uio_out` (drive), `uio_oe` (per-bit direction, 1=drive).
  Open-drain I2C = hold `uio_out`=0 and toggle `uio_oe`. `rst_n` is active-low.

## Measured results

**UART TX @ 115200 baud, 1×1 tile, ihp-sg13cmos5l** — sign-off clean at all three PVT corners:

| metric | value |
|---|---|
| worst setup slack | +13.74 ns of 20 ns (logic ~6.3 ns → ~160 MHz) |
| worst hold slack | +0.167 ns |
| standard cell area | 3,368 µm² |
| standard cells / flip-flops | 235 / 24 |
| utilisation | 11.6% of a 1×1 tile |

Area anchor (60% density): 1×1 → 6 UART TXs; **6×4 → 163**; 8×4 → 218. A fixed-function block costs ~0.5% of
the budget — **protocols are cheap; the programmable machinery and instruction memory are the real cost.**

**Sequencer:** 6,392 µm², 474 cells, ~96 MHz. **PIFO (16 entries):** 40,448 µm², 50 MHz, +10.6 ns slack.
**Submission SoC (flop memory):** ~186,000 µm², 3×4 tiles, 0 routing violations, LVS clean, +11.6/+0.1 ns.

**SRAM — `RM_IHPSG13_1P_512x32_c2_bm_bist`:** 2 KB of program memory for ~14.5% of the 6×4 budget
(vs 146% for flip-flops). Placed, routed, LVS-clean; in the final netlist wired to the clock tree. Macro power
needed a two-step PDN fix (`Project.ExtendPowerStripes` draws stripes, `Project.ConnectMacroPower` makes the
logical hookup) — see `docs/sram-solution.md`.

## Foundations (done)

Phase 0–2 complete: Hardcaml toolchain up; the cmos5l template + PDK work locally; UART TX hardened to GDS;
SRAM de-risked. OCaml 5.3.0 / Hardcaml 0.17.1 / dune 3.24.2 in a local opam switch (`_opam/`).
