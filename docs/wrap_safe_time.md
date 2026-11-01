# A1 — Wrap-safe time (design note)

## Problem

The time base fires an appointment when the free-running counter `now` reaches an
appointment's `deadline`. The RTL today uses a plain **unsigned** compare on a
16-bit counter:

```verilog
// src/pe_soc.v
wire fire = started & head_valid & (tb >= head_key);
```

16 bits wraps every `2^16 = 65,536` ticks (~1.31 ms @ 50 MHz). After the first
wrap, a still-future `head_key` becomes numerically larger than the wrapped `tb`,
so `tb >= head_key` reads false and the deadline is **stranded**; a freshly
enqueued appointment can also fire early. Any sustained run or long servo frame
crosses a wrap, so this is a correctness bug, not a corner case.

## Fix: serial-number (RFC-1982) arithmetic

Within a bounded scheduling horizon of at most **half** the counter range,
"deadline has arrived/passed" is decided by the **sign of the W-bit difference**
`(now - deadline)` in two's complement, which stays correct across wrap.

### Exact comparison rule (proven)

```
fire = ( (now - deadline)[W-1] == 0 )          // top bit of the W-bit subtraction is 0
     = ( signed_W(now - deadline) >= 0 )        // equivalent signed-difference form
```

Equivalently, "deadline is still ahead" is exactly `(now - deadline)[W-1] == 1`.
The subtraction wraps mod `2^W` for free in hardware — that wrap is what makes
the rule correct, not something to avoid.

### Horizon bound (proven, and proven tight)

Measured against an idealized unbounded clock, the true offset
`td = now_ideal - deadline_ideal` of every **live** appointment must satisfy:

```
-H <= td <= P      with   H = 2^(W-1)   (deadline at most 2^(W-1) ticks ahead)
                          P = 2^(W-1)-1 (overdue by at most 2^(W-1)-1 ticks)
```

i.e. every live deadline sits within the half-range window of `now`. This is the
RFC-1982 condition ("serial numbers must stay within `2^(W-1)` of each other").
`formal/wrap_safe_time_z3.py` also proves the bound is **tight**: relaxing the
look-ahead by a single tick (`H+1`) produces a counterexample where the rule
fires a far-future appointment early.

## Adopted timestamp width

**Adopt 32-bit timestamps** for `now`/`tb`, deadlines/`head_key`, and queue keys.
At 50 MHz a 32-bit counter wraps every `2^32` ticks ≈ **85.9 s**, and the proven
horizon `H = 2^31` ticks ≈ **42.9 s** of look-ahead — far beyond any realistic
servo frame or appointment runway, versus ~0.65 ms of safe horizon at 16 bits.
The proof script runs the identical properties at both W=16 and W=32.

## One-line change for the RTL and the certifier

- **RTL** (`src/pe_soc.v` time base): replace the unsigned compare

  ```verilog
  wire fire = started & head_valid & (tb >= head_key);
  ```

  with the signed-difference (serial-number) compare

  ```verilog
  wire fire = started & head_valid & (~ (tb - head_key)[W-1]);   // signed_W(tb-head_key) >= 0
  ```

  where `W` is the adopted width (32). The `late` flag `(tb > head_key)` becomes
  the same signed form: `late <= (tb != head_key) & ~((tb - head_key)[W-1])`.
  All of `tb`, `head_key`, `seq_now`, `q_delta` and the PIFO key width widen from
  16 to `W` bits; no other logic changes.

- **Schedulability certifier**: add the horizon invariant it must enforce — every
  live appointment's key is within `H = 2^(W-1)` ticks ahead of `tb`
  (`0 <= signed_W(head_key - tb) <= 2^(W-1)` for every queued entry). This is the
  precondition the z3 proof assumes; the certifier discharges it so the proven
  rule is sound in deployment.

## Reproduce

```
python3 formal/wrap_safe_time_z3.py
```

Prints `PROVEN` per property per width and exits non-zero on any failure.
Proven properties: P1 soundness (never early / never late / fires at the exact
tick), P2 no stranded deadline across wrap, P3 horizon bound is tight — all for
W = 16 and W = 32.
