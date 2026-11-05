# Independent async receive + reactive execution across all four threads

Status: WORKS on real RTL (src/pe_soc_mt_hs_rx.v, module tt_um_barsat_pe_chip_mt_hs_rx),
branch feature/async-rx-reactive. Turns the four-thread zero-jitter emitter into four
independent transceivers. Emit/multi-apply/zero-jitter fire path is byte-identical to the
shipped submission.

## What was added (additive, no ISA change needed)
- Per-thread edge-capture unit (TSTAMP) + 16-entry RX FIFO, confined to own(t).
- pin_in masked to own(t): a thread reacts (WAITPIN/BRPIN) only to its OWN input pins.
- Per-thread WAITPIN sync: PIFO exports thread_empty[t]=(count[t]==0); each sequencer's
  q_empty reads its OWN FIFO, not the global queue (pifo_headsort_rx.v + the SoC wiring).
- WAITPIN-skip arbiter (deadlock-free; decoded from opcode, not `stalled`).

## Verified (RTL sim, re-run independently)
- rtl/pe_soc_mt_hs_rx_4t_tb.v: all 4 threads concurrently SAMPLE+RXLD+echo their own
  pins, distinct values, no cross-thread leakage (pin7 stays 0). PASS 4/4.
- rtl/pe_soc_mt_hs_rx_isolation_tb.v (2-safety, A=thread1 & A=thread3): thread A's
  receive VALUE, acc, the SCHEDULED SAMPLE capture tick (tb=26), and reactive-output
  VALUE are BIT-IDENTICAL under light vs busy sibling load. PASS.
- Zero-jitter cover TB on the rx top: PASS (emit path unperturbed).

## The isolation guarantee (precise + honest)
1. RECEIVE is fully isolated: what a thread captures/samples/timestamps is a function of
   its own input pins (own(t)) + its own program ONLY -- independent of sibling input,
   programs, and queue load. Masked by construction.
2. SCHEDULED-AHEAD timing is zero-jitter: an appointment scheduled before its fire time
   (including a SAMPLE at key=now+delta) fires at its exact tick regardless of sibling
   load (verified: SAMPLE capture tb=26 identical across loads) -- the receive-side
   analog of the emit-side zero-jitter guarantee.
3. REACTION VALUE is isolated: the value a thread drives in response is isolated.
4. REACTION LATENCY (fire-when-ready) is BOUNDED, not zero-jitter: an output whose data
   is not known until the receive completes must be issued overdue, so it fires at its
   ISSUE tick, whose timing shares the round-robin issue bandwidth (the WAITPIN-skip
   arbiter shifts a thread's grant share). Measured coupling: 2-4 ticks. This is
   intrinsic to "react to what you just received," not a defect; it is BOUNDED by the
   arbiter frame. For jitter-free reactions, schedule the response as a FUTURE
   appointment (advance `now` past tb after RXLD) -- existing verbs, no ISA change.

## Cost / feasibility (6x4 / 50 MHz harden, src/runs/mt_hs_rx -- DONE)
+20.7% cells / +1099 flops (4x capture+FIFO) vs mt_hs. FEASIBLE and precheck-PASS:
- setup WS fast/typ/slow +11.64 / +9.35 / +3.88 ns (WNS 0 all corners); hold positive all corners.
- route/Magic/KLayout DRC 0, LVS clean, antenna 0, max-cap 0. Official TT precheck PASS.
- util 0.83 (vs baseline 0.685) -- rides the tile hard. 4 slow-corner max-slew flags (baseline 0):
  the known waivable class (timing still meets +3.88 ns; DRC/LVS clean). Util at 83% limits slew-repair
  headroom even at DESIGN_REPAIR_MAX_SLEW_PCT=50. To reach baseline-grade 0-slew: trim the RX FIFOs
  (16->8 deep drops util + frees repair room) or relax the die. Feasibility does NOT require trimming;
  full-clean signoff does. This is a demonstrated capability variant, not the shipped submission.

## THE 4x4 SHOWCASE (rtl/pe_soc_mt_hs_rx_4proto_tb.v) -- verified
Four threads concurrently RECEIVE four DISTINCT protocol classes on their own pins, each
host-decoded off its own RX FIFO, each isolated (solo==concurrent bit-identical, owned-bit-only):
  thread0 UART-8N1 (async serial, pin0): 0x53 / 0x2C
  thread1 SPI mode-0 (clocked serial, pin2=SCK/pin1=MOSI): 0xA5 / 0xC3
  thread2 Manchester (line-coded / 10BASE-T class, pin4): 0x3C / 0xF0
  thread3 pulse-width (DShot/servo class, pin5): 0x9B / 0x66
Honest notes: pin3 is the RUN line so Manchester data uses pin4 (own(2)); thread3's PWM decode
is a single width-threshold sample per bit (not a 2-edge TSTAMP subtraction) to fit the 32-word
thread program -- a genuine pulse-width decode, full 8 bits. All four carry 8-bit payloads.
