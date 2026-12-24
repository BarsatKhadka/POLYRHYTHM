# selfadapt — the self-adapting protocol-emulator loop (end to end)

Demonstrates TEMPO's headline debugging/reverse-engineering use case as one closed
loop on the reference model, built from existing infrastructure:

```
observe  ->  infer  ->  compile  ->  reload  ->  participate
```

1. **OBSERVE** — the A3 **TSTAMP** edge-capture firmware harvests the incoming
   transition timestamps (same harvester as `test/edge_recognize`).
2. **INFER** — host-side autobaud recovers the bit period as the **gcd of the edge
   gaps** and checks 8N1 framing, reporting a **confidence** score. The same math as
   `test/infer` / `test/edge_recognize`, plus an explicit **REFUSE** path.
3. **COMPILE** — the inferred period generates a UART-RX firmware: 8 **SAMPLE**
   appointments at the inferred bit centres (the `test/a3emu` A3 pattern),
   parameterised by the recovered baud.
4. **RELOAD** — the same machine loads the generated program. On-silicon reload is
   separately proven on the real RTL (`rtl/pe_soc_reprog_tb.v`, `0x55 -> 0xA5`).
5. **PARTICIPATE** — the generated receiver, fed the *same* line, recovers the byte:
   `recovered == sent`, no RTL change.

## Run

    export PATH=_opam/bin:$PATH
    dune exec ./test/selfadapt/selfadapt.exe     # or: dune runtest

## What it shows

- **Success** — two *unknown, non-standard* bauds (bit periods 373 and 211 ticks,
  hidden from the receiver): inferred exactly (confidence 1.00), firmware generated,
  bytes `0xB4` / `0x3C` recovered end to end.
- **Honest failure** — an aperiodic / out-of-family line (gcd of gaps ≤ 1): the
  inferrer **refuses** and emits **no firmware**, rather than guessing.

## Honest scope

This is **parameter recovery within a known protocol family** (UART), *not*
arbitrary-unknown-protocol discovery. The inference is the real gcd-autobaud math;
the firmware is really generated from the recovered period; the recovered byte really
equals the transmitted one. The hardware RELOAD/PARTICIPATE steps are proven
separately on the real RTL + gate netlist (`rtl/pe_soc_reprog_tb.v`,
`test/loopback_rtl`, `test/a3emu`); this driver closes the full chain on the model.
