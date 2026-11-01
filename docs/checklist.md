# PE-Chip: World-Tier Master Checklist

Oct 31, 2026 · @Elissa

## How to use this doc

The goal is an entry no judge can fault: maximally flexible, novel because of one idea, and verified more rigorously than any other submission. Every item below has an ID, a priority, and a "Done when" line. An item is checked off only when its "Done when" is met by a command in CI, not by someone's word.

Priority tiers:

- **P0 (must win):** without these the entry is not top tier. Finish all P0 before starting P2.
- **P1 (separates us from strong entrants):** the depth that makes judges remember the entry.
- **P2 (moonshot):** beyond what anyone expects. Start only with spare capacity.

The calendar is fixed even with unlimited agents: submission closes January 18, 2027. Team size buys parallelism, not time. Integration, sign-off runs (GitHub Actions has a 6 hour limit) and review are serial, so the last two weeks are frozen for sign-off and documentation (see Rules).

Two things from the organizers shape everything. There is no silicon back for CMOS5L and no characterized pad data, so all timing claims must tolerate unknown I/O delays. And flops do not reset to 0, and the design loses state when deselected, so reset and reload are first-class features, not afterthoughts.

## Judging criteria mapped to work

The organizers named flexibility as the main criterion, so the single strongest piece of evidence is new protocols implemented by people who never touched the RTL. Everything else supports that.

| What judges look at (from the FAQ) | How we win it | Workstreams |
| --- | --- | --- |
| Flexibility: reprogrammed for protocols it was not designed for | Blind held-out protocols, written by a separate team from datasheets, with zero RTL changes; a timing-diagram-to-firmware compiler | D, B |
| Which protocols are demonstrated | UART, SPI, I2C in every mode and both roles; low-speed USB and 10BASE-T done mostly on chip; 30+ more | C |
| Anything unique the architecture makes possible | Timing as data in both directions; one spec, two firmwares; provable temporal isolation between concurrent protocols; firmware-calibrated pad skew | B |
| How it was designed and verified | End-to-end formal proofs on the real RTL, third-party oracles, real host stacks talking to the simulated chip | E |
| Concurrency and controller/target roles (a plus) | Hardware threads sharing one appointment queue, with isolation proofs | A, B, C |
| USB and Ethernet: more of the protocol on chip is better | Generic programmable primitives for line coding, CRC, bit stuffing and clock recovery | A, C |
| Required deliverables | Public repo, RTL, tests, passing Tiny Tapeout GDS and precheck, architecture and ISA docs, toolchain, examples, verification write-up, AI-use description | F, D, I |

## Workstream A: architecture v2

Architecture v2 fixes every hole a reviewer could find in v1 and adds the primitives that USB, Ethernet, target roles and concurrency need. All changes still flow from the single ISA definition in `lib/isa`; no hand-written second copy of anything.

- [ ] **A1 (P0) Wrap-safe time.** Pick a timestamp width (32 bits suggested) and use serial-number comparison for "now >= deadline". Done when: a formal proof shows correct firing across counter wraparound, and a simulation runs a 20 ms servo frame and a run long enough to wrap the counter at least twice.
- [ ] **A2 (P0) Atomic multi-pin appointments.** Appointment becomes (time, pin mask, values, drive mode). Done when: SPI clock and data, parallel buses and stepper phases change on the same cycle, proven by a formal property and seen in gate-level simulation.
- [ ] **A3 (P0) Input appointments.** Add a timed sample ("at time t, capture pins m") and edge timestamp capture ("record the time of the next edge on pin p"), both scheduled through the same queue. Done when: UART RX, 1-Wire read slots and IR-NEC decode work with no protocol-specific logic.
- [ ] **A4 (P0) Receive path to host.** A small RX FIFO readable over the host SPI port, with overflow flag. Done when: the host reads back received bytes in the whole-chip testbench.
- [ ] **A5 (P0) Backpressure.** Define and implement what a push does when the queue is full (stall the issuing thread) and expose a high-water mark. Done when: specified in `docs/execution_spec.md`, proven no lost or reordered appointments, and modeled by the schedulability certifier (E-workstream).
- [ ] **A6 (P0) Input synchronization.** Two-flop synchronizers on every input, with the fixed latency a documented constant the compiler and certifier both use. Done when: a CDC check passes clean and the latency appears in the ISA definition.
- [ ] **A7 (P0) Reset and reload.** Reach a known state from any initial flop values under `rst_n`; document the reload sequence after deselect. Done when: formal proof from a fully symbolic initial state, plus X-propagation simulation, plus a test that deselects, reselects and reloads.
- [ ] **A8 (P0) Hardware threads.** N program contexts (4 suggested) issuing into one shared appointment queue. Each thread has a pin ownership mask and a reserved queue quota. Done when: UART, SPI and I2C run at once in the whole-chip testbench, each decoded independently.
- [ ] **A9 (P1) Programmable primitives, not protocol blocks.** A generic LFSR/CRC unit (polynomial, width up to 32, init, reflect, xor-out), a generic bit-stuffing and destuffing unit (run length and polarity), and a table-driven line coder (NRZI, Manchester, biphase). Done when: the same units, configured by firmware, serve USB CRC5/CRC16, Ethernet CRC32, CAN CRC15, 1-Wire CRC8 and SENT CRC4, with nothing named after any protocol in RTL.
- [ ] **A10 (P1) Minimal parsing datapath.** A few registers, compare-and-branch on received data, and a packet buffer (SRAM macro if area allows). Done when: firmware can match a USB address and an Ethernet MAC address and respond, with the ISA still generated from one definition.
- [ ] **A11 (P1) Read-while-drive.** Compare the driven value against the sampled pin every bit. Done when: I2C multi-controller arbitration and CAN arbitration both work, and bus contention raises a flag.
- [ ] **A12 (P1) Clock target.** Choose a clock that divides the hardest protocol cleanly: 10BASE-T has 50 ns half-bits, so 100 MHz gives exactly 5 cycles. Done when: post-route STA closes at all three corners with at least 15% margin, or the chosen lower clock and its protocol consequences are documented.
- [ ] **A13 (P1) Telemetry.** Per-thread counters for late events, queue high-water mark, RX overflow, arbitration loss. Done when: readable over the host port and used by at least one test.
- [ ] **A14 (P1) 8x4 upgrade path.** When the 8x4 template ships, decide what the extra area buys (more queue entries, threads, or SRAM) using the scaling study (G3). Done when: the decision and its data are recorded.
- [ ] **A15 (P2) Sub-cycle output timing.** Double-data-rate or delay-tap output for finer edge placement. Done when: measured resolution improvement in gate-level simulation, or a written reason it is not worth the area.
- [ ] **A16 (P0) ISA v2 freeze.** All A-items that change the ISA are merged, and the ISA is frozen. Done when: tagged release; any later change needs a written justification and full regression.

## Workstream B: the novelty stack

The entry should be remembered for one idea with many consequences: timing is data, in both directions. Each item below is a capability that follows from that idea and that a conventional CPU-plus-peripherals design cannot easily claim. Together they are the "unique things the architecture makes possible" the judges asked for.

- [ ] **B1 (P0) Timing as data, both directions.** Outputs are scheduled appointments (v1); inputs become timestamped events (A3). Clock recovery, baud detection and pulse decoding become ordinary computation on timestamps. Done when: UART RX at an unknown baud rate, IR-NEC and 10BASE-T clock recovery all run from edge timestamps with no dedicated recovery hardware.
- [ ] **B2 (P0) One spec, two firmwares, one chip.** The DSL compiles a single protocol description into an emitter firmware and a recognizer firmware. Done when: for every protocol in the exhaustive set, one thread emits and another thread recognizes over looped-back bidirectional pins, exhaustively over the value space, in the whole-chip RTL and the gate-level netlist. No hand-written recognizers remain.
- [ ] **B3 (P0) Certified timing in the toolchain.** The assembler runs the schedulability certifier and refuses to emit a firmware that could miss a deadline, printing the worst-case slack and the offending appointment. Done when: certifier models two-phase fetch, queue capacity, backpressure, thread quotas and input-synchronizer latency, and its soundness is checked (E9).
- [ ] **B4 (P1) Provable temporal isolation.** With pin ownership masks and reserved queue quotas, one thread's program cannot change another thread's pin timing. Done when: a formal non-interference proof on the RTL shows thread A's output trace is identical for any two programs running in thread B. This is the headline result for concurrency; no comparable entry is likely to have it.
- [ ] **B5 (P1) Firmware-calibrated pad skew.** The organizers have no pad characterization for CMOS5L. Because timing is data, a per-pin delay offset table is applied when an appointment is pushed, so board and pad skew are corrected in firmware after fabrication. Done when: gate-level simulation with injected per-pin delays shows edges re-aligned to within one clock after calibration.
- [ ] **B6 (P1) Built-in self-test of any protocol.** At boot, an emitter thread drives a recognizer thread through a loopback and reports pass or fail over the host port. Done when: BIST runs for at least five protocols and catches an injected fault.
- [ ] **B7 (P1) Timing diagram in, firmware out.** Accept WaveDrom JSON (the format datasheets and engineers already draw in) and compile it to emitter and recognizer firmware. Done when: at least three held-out protocols (D3) are implemented by drawing their timing diagram, with no hand-written assembly.
- [ ] **B8 (P1) On-chip protocol bridge.** Concurrency plus listening makes bridging possible: receive on one protocol, retransmit on another. Done when: a UART-to-SPI and an I2C-target-to-UART bridge run in the whole-chip testbench with measured latency.
- [ ] **B9 (P2) Deterministic replay.** Given a firmware and an input trace, the output trace is cycle-exact and reproducible. Done when: a record and replay tool reproduces a captured session bit-for-bit in the emulator and the RTL.
- [ ] **B10 (P2) Expressiveness result.** State and argue which class of protocols the ISA can express (for example, timed automata with bounded counters, given clock resolution and reaction latency), with counterexamples at the boundary. Done when: a written theorem with proof sketch, checked against every implemented protocol and the frontier tests (G6).

## Workstream C: protocols, roles and concurrency

UART, SPI and I2C must be complete in every standard setting and both roles; that is the floor. Low-speed USB and 10BASE-T done mostly on chip are the stretch goals the organizers named, and finishing both is what makes the entry unmatched. Every protocol is checked by an oracle written independently of its generator (E-workstream).

- [ ] **C1 (P0) UART, complete.** Baud rates 1200 to at least 921,600; 5 to 9 data bits; parity none, even, odd, mark, space; 1, 1.5 and 2 stop bits; TX and RX; RTS/CTS flow control; break and framing-error detection; auto-baud from edge timestamps. Done when: every combination passes against a third-party UART model, and the full settings matrix is in CI.
- [ ] **C2 (P0) SPI, complete.** Modes 0 to 3, MSB or LSB first, 8 to 32 bit words, multiple chip selects, controller and target. Done when: both roles pass against a third-party SPI model at every mode, and the maximum target-mode clock (limited by synchronizer latency) is measured and documented.
- [ ] **C3 (P0) I2C, complete.** 100 kHz and 400 kHz (1 MHz as P1), controller and target, 7-bit and 10-bit addressing, repeated start, clock stretching in both directions, ACK/NACK, general call, bus recovery with nine clocks, multi-controller arbitration (A11). Done when: passes against a third-party I2C model with an open-drain pull-up rise-time model, at both speeds and both roles.
- [ ] **C4 (P1) Quad SPI and SMBus.** Quad SPI flash read; SMBus timeouts and PEC (CRC8 via A9). Done when: reads a modeled quad flash and passes SMBus PEC checks.
- [ ] **C5 (P1, stretch) Low-speed USB device, on chip.** 1.5 Mbit/s, NRZI, bit stuffing and destuffing, SYNC, EOP (SE0), PID check, CRC5 and CRC16 by A9, and a reply inside the bus turnaround timeout. External parts on a Pmod: series resistors and the 1.5 kΩ pull-up on D- that marks a low-speed device. Done when: a real Linux kernel enumerates the simulated chip as a HID keyboard and receives keystrokes (H3).
- [ ] **C6 (P1, stretch) 10BASE-T, on chip.** Manchester TX at 10 Mbit/s, normal link pulses every 16 ms, preamble and SFD, CRC32 by A9, minimum-frame padding, RX clock recovery from edge timestamps (B1). External parts on a Pmod: magnetics, a differential driver and a receive comparator, since there are no analog pads. Done when: the simulated chip answers ARP and ICMP ping from a real Linux network interface (H4). UDP echo is P2.
- [ ] **C7 (P1) Breadth to 40+ protocols in 8+ families.** Keep the existing 24 and add CAN (with arbitration and bit stuffing), LIN, I2S, MIDI, PS/2 host and device, DMX receive, Wiegand, DCC and SDI-12. Done when: each has an independent oracle and a CI test. Count only protocols, not features ("ACK/NACK branch" is part of I2C, not a protocol).
- [ ] **C8 (P0) Role matrix.** Every protocol that has controller and target roles supports both. Done when: a generated table in the docs shows protocol by role by test status, built from CI results.
- [ ] **C9 (P0) Concurrency demonstrations.** UART, SPI and I2C running at once on separate threads; then four protocols at once at maximum rates. Done when: each stream decodes independently, the certifier signs off the combination, and the isolation proof (B4) covers the configuration.
- [ ] **C10 (P0) Pin and Pmod map.** Every protocol fits the 8 inputs, 8 outputs and 8 bidirectional pins, and needed external parts are documented per protocol, following Tiny Tapeout's recommended pinouts where they exist. Done when: one table lists pins, Pmod and external parts for every protocol.

## Workstream D: toolchain and the flexibility proof

The organizers' main question is whether the chip can be reprogrammed for protocols it was not designed for. The answer must be an experiment, not an argument: a separate team, with no RTL access, implements protocols chosen after the RTL freeze.

- [ ] **D1 (P0) Complete toolchain.** DSL, compiler, assembler, disassembler, multi-thread linker and loader, as one tool with clear error messages. Done when: one command goes from a protocol source file to a certified, loadable image, and every example in the repo builds that way.
- [ ] **D2 (P0) Generated ISA reference.** The ISA manual (encodings, timing per instruction, semantics) is generated from the single ISA definition. Done when: CI fails if the manual and the definition disagree.
- [ ] **D3 (P0) Blind held-out protocol trial.** After the RTL freeze, a third party (someone outside the core team) picks at least 10 protocols, and the list is committed by hash before anyone sees it. A separate team (people or agents) with read access only to the public docs and toolchain implements them from datasheets. Done when: each protocol is recorded with time to first working version, lines of source, number of attempts, and any limitation hit, and zero RTL changes were made. Publish the failures too.
- [ ] **D4 (P1) Hostile protocol set.** Include protocols chosen to stress the design: DHT22 single-wire read timing, N64/GameCube joybus (1 µs bits, reply timing), Sony SIRC, HX711, TM1637, 3-wire SPI with a shared data line, 1-Wire overdrive, HDQ. Done when: each is implemented or its failure is explained against the expressiveness result (B10).
- [ ] **D5 (P0) Certified example library.** Every supported protocol has an example firmware that passes the certifier and its oracle test. Done when: the library builds in CI with the certificate slack printed per example.
- [ ] **D6 (P1) Debugger and trace views.** Single-step in the emulator, an appointment-queue view, and VCD output aligned with source lines. Done when: a newcomer can find a seeded timing bug with it in a usability test.
- [ ] **D7 (P1) Browser playground.** The emulator compiled to JavaScript (js\_of\_ocaml): write a protocol, see its waveform and certificate. Done when: hosted from the repo and linked from the README.
- [ ] **D8 (P2) Editor support.** Syntax highlighting and inline certifier errors for the DSL. Done when: works in VS Code.

## Workstream E: verification

This is where the entry wins outright. The rule: every important property is proven on the real generated RTL (not only a model), checked again on the netlists, and attacked by oracles written by strangers. A single bug should have to fool a proof, a third-party model and a fuzzer at once.

- [ ] **E0 (P0) Verification plan and traceability.** A written plan that lists every requirement (from the execution spec and the FAQ) and the checks that cover it. Done when: a generated matrix of requirement by check by status, with no requirement uncovered.

### Formal proofs on the generated RTL

- [ ] **E1 (P0) End-to-end timely delivery.** For every appointment pushed with deadline d, the pins take its values at cycle d plus a fixed output latency, or the late flag is set. Done when: an unbounded proof (k-induction or invariants) passes in SymbiYosys on the generated Verilog, closing the "proved only on a model" gap.
- [ ] **E2 (P0) Queue correctness, unbounded.** No appointment lost or duplicated, minimum always popped first, ties broken by issue order, occupancy exact. Done when: unbounded proof on RTL at the shipped depth.
- [ ] **E3 (P0) Reset from any state.** From fully symbolic initial flop values, `rst_n` reaches the defined state within a bounded number of cycles. Done when: proven on RTL (A7).
- [ ] **E4 (P0) Progress.** No deadlock: every thread either advances, waits on a pin or timeout it asked for, or is stalled by its own full quota; the host port always responds. Done when: liveness properties with fairness proven on RTL.
- [ ] **E5 (P0) Decoder equals ISA, v2.** Extend the existing shared-code equivalence to every v2 instruction. Done when: formal equivalence, not random sampling.
- [ ] **E6 (P0) Formal equivalence through the flow.** RTL equals the post-synthesis netlist equals the post-route netlist. Done when: Yosys EQY (or equivalent) proves both steps, replacing the 20,000-operation random comparison.
- [ ] **E7 (P1) Temporal isolation proof.** Self-composition: two copies of the design run the same thread A and different programs in thread B; thread A's pins must match. Done when: proven on RTL for the shipped thread count and quotas (B4).
- [ ] **E8 (P1) Symbolic inverse.** Prove decode(emit(x)) = x and emit injective symbolically for parametric families (UART for all widths, parities and stop bits; SPI for all modes and word sizes), not just over finite spaces. Done when: SMT proofs pass, closing the "exhaustive, not symbolic" limit.
- [ ] **E9 (P1) Certifier soundness.** If the certifier accepts a firmware, the RTL never sets the late flag running it. Done when: bounded model checking over all programs up to a stated length and thread count finds no counterexample, plus 1,000,000 random certified programs run late-free. A mechanized proof (Lean or Coq) is P2.
- [ ] **E10 (P1) Compiler translation validation.** Each compile emits a proof obligation that the ISA program matches the DSL semantics, discharged by SMT. Done when: runs on every example in CI. A fully mechanized compiler proof is P2.

### Oracles and models written by others

- [ ] **E11 (P0) Third-party bus models.** Run cocotb with independently written extensions (UART, SPI, I2C, Ethernet, USB models from public cocotbext packages) as checkers. Done when: every protocol is checked by at least two independent oracles, one written outside the team.
- [ ] **E12 (P0) sigrok decoding in CI.** Every simulation VCD is decoded by sigrok's protocol decoders and compared with the expected transactions. Done when: wired into CI for every protocol sigrok supports.
- [ ] **E13 (P0) Vendor device models.** Use vendor-published Verilog models where they exist (SPI and quad-SPI flash, I2C EEPROM) as the device on the other end. Done when: the chip reads a JEDEC ID and an EEPROM page from vendor models in simulation.
- [ ] **E14 (P0) Electrical behavior models.** Open-drain with pull-up rise time, bus contention, high-impedance as X, USB J, K and SE0 line states, differential pairs. Done when: I2C, 1-Wire, USB and Ethernet tests run with these models, not ideal wires.

### Adversarial adequacy

- [ ] **E15 (P0) Differential fuzzing.** Grammar-based random programs (all threads, all instructions, edge cases like wrap and full queue) run on the emulator, the RTL (Verilator) and the gate-level netlist; every appointment and pin change compared. Done when: coverage-guided fuzzing runs nightly and its coverage is reported.
- [ ] **E16 (P0) Mutation score.** Mutate the RTL (Yosys mcy) and the oracles. Done when: at least 95% of mutants are killed and each survivor is explained in a published list.
- [ ] **E17 (P0) Coverage closure.** Line, toggle, FSM and functional coverage: queue full, counter wrap, timestamp ties, late events, every instruction in every thread state. Done when: 100% or each gap waived with a written reason.
- [ ] **E18 (P1) Receiver robustness.** Feed recognizers glitches, runt pulses, noise, wrong baud and truncated frames. Done when: no input can wedge a thread past its timeout (proven, E4) and every error is flagged in fuzzing.
- [ ] **E19 (P1) Metastability injection.** Randomly add one cycle of latency at synchronizer outputs in simulation. Done when: all protocol tests still pass.
- [ ] **E20 (P1) Red team and bug log.** A separate team whose only job is to break the design. Done when: a public bug log lists every bug found, its root cause class, the check that should have caught it, and its regression test.

### Gate level with real timing

- [ ] **E21 (P0) SDF gate-level simulation.** Back-annotate timing from the final routed design at all three corners and run the whole-chip suite, including USB and Ethernet. Done when: all pass at every corner.
- [ ] **E22 (P0) Pad-delay envelope.** CMOS5L pads are uncharacterized, so sweep input and output delays and per-pin skew in gate-level simulation. Done when: a table shows, per protocol, the delay range where it still meets its spec, before and after calibration (B5).

## Workstream F: physical design and sign-off

The submission must pass the stock Tiny Tapeout flow, since that is how winners reach the shuttle. Treat sign-off as continuous, not a final step: every merge to main produces a GDS.

- [ ] **F1 (P0) GDS on every merge.** The Tiny Tapeout GDS action runs on each merge to main: precheck, DRC, LVS and antenna all clean. Done when: a CI badge shows it, and a failing precheck blocks the merge.
- [ ] **F2 (P0) Local hardening.** A pinned, scripted local run of the same flow for when GitHub Actions approaches its 6 hour limit. Done when: one command reproduces the CI GDS bit-for-bit or with a documented difference.
- [ ] **F3 (P0) Multi-corner timing, setup and hold.** Post-route STA at all three corners, including I/O paths. Done when: positive setup and hold slack at every corner, with the margin target from A12, and the report committed.
- [ ] **F4 (P0) Clean clocking and reset.** One clock domain from the Tiny Tapeout clock pin, no gated or generated clocks, a synchronized reset release. Done when: a lint and CDC run reports zero violations.
- [ ] **F5 (P0) Fits 6x4, ready for 8x4.** The submitted design fits 6x4; a configuration for 8x4 is ready to switch when the template ships. Done when: both configurations pass precheck.
- [ ] **F6 (P1) SRAM variant.** Follow Ken Pettit's IHP SRAM walkthrough (RTL, LibreLane config, Metal4 power, sign-off) for program and packet memory. Done when: the SRAM variant passes precheck, and the choice between flop and SRAM memory is made with area and timing data.
- [ ] **F7 (P1) Power estimate.** Switching activity from simulation VCDs per protocol, fed to the power analysis. Done when: a table of estimated power per protocol and per thread count.
- [ ] **F8 (P1) Physical reports.** Utilization, congestion and an area breakdown by block. Done when: generated in CI and used in the scaling study (G3).
- [ ] **F9 (P0) Repo matches the Tiny Tapeout template.** `info.yaml`, pin documentation and the docs folder follow the template so the entry drops onto a shuttle unchanged. Done when: the template's own checks pass.

## Workstream G: performance and evaluation

The claim to prove with numbers: the novelty is also why the performance is good. One shared appointment queue should cost less area per concurrent protocol than per-pin timers or fixed peripheral blocks. Every number comes from a CI command, under one synthesis flow.

- [ ] **G1 (P0) Headline metrics.** Clock frequency, timing resolution, maximum appointments per second, reaction latency (input edge to the earliest dependent output edge), threads, protocol count, area by block. Done when: one generated table, each value linked to the command that produced it.
- [ ] **G2 (P0) Cost of flexibility.** Synthesize open-source fixed-function UART, SPI, I2C, USB low-speed and 10BASE-T cores in the same flow and sum their area. Done when: a comparison of that sum against PE-Chip, which also does the 40+ other protocols.
- [ ] **G3 (P1) Scaling study.** Sweep queue depth (8, 16, 32, 64) and thread count (1, 2, 4, 8) against area and frequency; compare the comparator tree, the old linear chain and at least one other queue structure. Done when: plots exist and the shipped configuration is justified by them.
- [ ] **G4 (P1) Area per concurrent protocol.** Show how area grows as concurrent protocols are added, against a per-pin-timer design (PIO-style). Done when: a curve with both designs, same flow.
- [ ] **G5 (P0) Reaction-latency benchmarks.** USB turnaround response, I2C target clock-stretch response, maximum SPI target clock. Done when: measured in gate-level simulation and compared with each protocol's limit.
- [ ] **G6 (P1) Timing accuracy.** Edge-placement error histograms from gate-level simulation per protocol, against the protocol's tolerance. Done when: every protocol has a histogram and a margin number.
- [ ] **G7 (P1) PIO baseline.** Implement the core protocols on RP2040 PIO using a public PIO emulator. Done when: a table of program size, timing resolution and which protocols each can or cannot do, including where PIO wins.
- [ ] **G8 (P1) Frontier tests.** Attempt full-speed USB (12 Mbit/s) and faster Ethernet variants. Done when: the exact limit and its cause are documented and linked to the expressiveness result (B10).
- [ ] **G9 (P1) Ablations.** Remove one design choice at a time: ">=" firing, two-phase fetch, early config binding, reactive instructions, queue quotas. Done when: each removal is shown to break a named protocol or proof.

## Workstream H: host, board readiness and demo

There is no FPGA, so the substitute for "it runs on hardware" is "real software stacks talk to the simulated chip". The most convincing demo possible without silicon is a real Linux kernel enumerating the chip over USB and pinging it over Ethernet.

- [ ] **H1 (P0) Demo-board host driver.** Host code for the demo board's microcontroller, following Tiny Tapeout SDK conventions: select the design, reset, load firmware over SPI, verify by checksum readback, run, read RX data and telemetry, reload after deselect. Done when: the same host code runs against the Verilated chip through a pin-level bridge in CI.
- [ ] **H2 (P0) PC host library and CLI.** The same API in Python for a PC host. Done when: every example can be loaded and run from one CLI command in simulation.
- [ ] **H3 (P1) Linux enumerates the chip over USB.** Bridge the simulated chip to the Linux kernel through USB/IP, with a translation layer between USB/IP requests and wire-level packets on the simulated D+ and D- lines. Done when: `lsusb` shows the device and keystrokes arrive. Simulation speed versus kernel timeouts is the known risk; document any timeout changes.
- [ ] **H4 (P1) Linux pings the chip over Ethernet.** Bridge the simulated 10BASE-T pins to a Linux TAP interface. Done when: `ping` gets replies and ARP resolves.
- [ ] **H5 (P1) Pmod designs.** KiCad schematics for the USB, Ethernet, I2C pull-up and level-shifting Pmods the protocols need. Done when: the files are in the repo, matching the pin map (C10).
- [ ] **H6 (P1) Silicon bring-up plan.** The exact first-power-on test sequence for when chips arrive: reset check, loader check, BIST (B6), then each protocol. Done when: written and every step runs against the simulated chip.
- [ ] **H7 (P1) Captures judges can open.** Convert simulation output to sigrok session files so judges can inspect any protocol in PulseView with its decoder. Done when: one capture per protocol is in the repo.
- [ ] **H8 (P1) Demo video.** Under five minutes: the idea, concurrency, Linux enumeration and ping, the blind trial, and the verification dashboard. Done when: linked from the README.

## Workstream I: evidence, reproducibility and AI disclosure

Judges should be able to verify any claim in minutes. The evidence ledger is generated by CI, never edited by hand.

- [ ] **I1 (P0) Generated evidence ledger.** Every claim in the docs maps to a command, its latest result, the commit and the date. Done when: `docs/evidence.md` is generated in CI, and a claim with no ledger entry fails the docs build.
- [ ] **I2 (P0) One-command reproduction.** A Nix flake or Docker image with every tool version pinned. Done when: someone outside the team, on a clean machine, reproduces the full test suite and the GDS with one command, and reports the time it took.
- [ ] **I3 (P0) Verification dashboard.** One page showing proof status, coverage, mutation score, fuzzing hours, oracle results and GDS status. Done when: published from CI and linked from the README.
- [ ] **I4 (P0) AI-use record.** The FAQ requires describing AI use. Log which agents did what, which outputs were human-reviewed, and how AI-written code was verified (it passes the same proofs and oracles as everything else). Done when: kept continuously from now, not reconstructed at the end.
- [ ] **I5 (P0) Claim language rules.** Every claim is labeled proven, tested, or future, with its scope. Done when: a reviewer pass finds no claim stronger than its ledger entry.
- [ ] **I6 (P1) Outside review.** Send the repo to people who know the field (the Tiny Tapeout community, ARTIQ or PIO experts) and ask them to break it. Done when: their findings are logged and answered in the bug log (E20).

## Rules, anti-goals and risks

Four freeze dates keep a large parallel team from colliding at the end. The blind trial (D3) only means something after the RTL freeze.

| Freeze | Suggested date | What stops changing |
| --- | --- | --- |
| ISA v2 | November 22, 2026 | Instruction set and encodings (A16) |
| RTL features | December 13, 2026 | New hardware features; bug fixes only |
| Blind trial window | December 14, 2026 to January 3, 2027 | Nothing; held-out protocols are implemented in firmware only |
| Sign-off and docs | January 4 to January 16, 2027 | Everything except documentation; submit two days before the January 18 deadline |

Rules for every team and agent:

- Nothing is described as done without a passing CI command; "it works on my machine" does not count.
- Every bug found gets a regression test before the fix merges.
- The ISA definition stays the single source; no hand-written second copy of encodings or timing anywhere.
- Agents work on branches and merge only through CI, so parallel work cannot silently break the build.

Anti-goals:

- No protocol-specific hardware. Generic primitives (A9) are fine; a block named after a protocol undermines the whole thesis.
- No inflated counts. Features are not protocols, and test cases dominated by one protocol are reported as such.
- No new protocols after the RTL freeze except inside the blind trial; breadth is cheap, evidence is scarce.

Risks and fallbacks:

| Risk | Fallback |
| --- | --- |
| 100 MHz does not close after routing | Use 80 MHz (10BASE-T half-bit is exactly 4 cycles) and document the change |
| USB or Ethernet does not fit the area | Ship the 8x4 configuration if available; otherwise move packet buffers to an SRAM macro, or demonstrate the stretch goal at reduced scope |
| USB/IP bridge hits kernel timeouts at simulation speed | Raise timeouts in the bridge, or replay a recorded enumeration from a real host and check the chip's responses |
| Unbounded formal proofs do not converge | Ship bounded proofs with stated depth plus induction on the queue alone, and say so in the verification write-up |
| The 6 hour GitHub Actions limit is hit | Local hardening (F2) with the identical flow |

## Definition of done before documentation starts

Documentation and the paper begin when every P0 item is checked and the six results below are true. These six are the story the paper will tell; if one is missing, the paper is weaker in a way a judge will notice.

1. A separate team implemented at least 10 protocols chosen after the RTL freeze, with zero RTL changes, and the results (including failures) are published.
2. One protocol description compiles to an emitter and a recognizer that run together on the chip, verified exhaustively or symbolically.
3. Timely delivery, queue correctness and reset are proven on the generated RTL, and the netlists are formally equivalent to it.
4. UART, SPI and I2C pass third-party models in every standard setting, in both roles, concurrently.
5. At least one of the stretch goals works end to end: Linux enumerates the chip over USB, or pings it over Ethernet.
6. The Tiny Tapeout GDS action passes on the final commit, and an outsider reproduced everything with one command.
