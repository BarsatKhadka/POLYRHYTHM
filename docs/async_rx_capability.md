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

## Cost / feasibility
+20.7% cells / +1099 flops (4x capture+FIFO) vs mt_hs. 6x4/50 MHz re-harden: fits
(passed legalization) -- final signoff numbers pending (src/runs/mt_hs_rx).
