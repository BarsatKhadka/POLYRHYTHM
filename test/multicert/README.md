# multicert — combined four-thread timing-admission certificate

`test/schedcert` certifies **one** firmware's A2 runway (every appointment is
produced before its deadline). On the shared-queue four-thread engine that is
necessary but not sufficient: the PIFO has a **single fire port**, so a thread's
due appointment can be delayed by other threads contending for that port.

`formal/temporal_isolation_z3.py` proves that delay is bounded and
program-independent at **QF = (N−1)·QUOTA + POOL = 3·3 + 4 = 13 cycles**
(N=4, QUOTA=3, POOL=4). This tool turns that proof into an **admission decision**
for a concrete four-thread configuration, reframing the guarantee from
"jitter ≤ 13 cycles" to the question that actually matters:

> is 13 cycles acceptable **for this protocol**?

13 cycles is a concrete time at a given clock — **260 ns at 50 MHz, 325 ns at
40 MHz** (the clock the four-thread engine closes at). That is negligible against a
slow UART bit-sampling margin but can violate a tight pulse-width tolerance.

For each thread the tool checks:
- **A2** — its own firmware is schedulable (worst-case runway slack ≥ 0), using the
  two-phase-fetch model from `test/schedcert`; and
- **ISO** — the worst-case cross-thread fire jitter `QF·period` ≤ the thread's
  **declared timing tolerance**.

The configuration is **ACCEPTED** iff every thread passes both, else **REJECTED**,
naming the offending thread/protocol and the failing margin.

## Run

```
export PATH=_opam/bin:$PATH
dune exec ./test/multicert/multicert.exe      # (also runs under `dune runtest`)
```

## What it demonstrates

Three configs over UART / SPI / PWM / I²C threads:
- **A** (PWM tolerance 2000 ns) → ACCEPTED at 50 and 40 MHz.
- **B** (PWM tolerance 200 ns) → REJECTED at both, naming PWM (200 ns < 260/325 ns).
- **C** (PWM tolerance 300 ns) → **ACCEPTED at 50 MHz (260 ≤ 300) but REJECTED at
  40 MHz (325 > 300)** — the certificate is clock-aware, not a fixed "13 cycles"
  slogan.

## Honest scope

The ISO bound is exactly the **proven** QF (no tighter), under its assumptions:
each thread stays within its reserved quota and A2 holds. The bound itself is
proved in `formal/temporal_isolation_z3.py` (inductive admission invariant +
bounded program-independent jitter + load-bearing negative control); this tool
only applies it per-protocol and compares against a declared tolerance.
