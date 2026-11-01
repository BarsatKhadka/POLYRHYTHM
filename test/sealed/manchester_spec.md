# Sealed held-out protocol: Manchester-encoded byte (biphase-L)

This spec is committed (hashed) BEFORE implementation, to prove the frozen
architecture (7 verbs, locked 31 Oct 2026) reaches a protocol it was not
designed for, using only existing verbs/config and the DSL. Manchester is a
distinct SIGNALING class (self-clocking line code), not one of the derivation
protocols (UART/SPI/I2C).

Parameters (the implementation must match exactly):
- half-bit = 10 cycles; bit period = 20 cycles.
- Encoding (G.E. Thomas convention): logical 0 = HIGH for the first half-bit then
  LOW for the second half-bit (a high->low mid-bit transition); logical 1 = LOW
  then HIGH (a low->high mid-bit transition).
- Byte order: MSB first.
- Line idle level: HIGH.
- Pin: 0.
- Test vector: transmit 0x4D. A decoder sampling the first quarter (t0 + k*20 + 5)
  and third quarter (t0 + k*20 + 15) of each bit k, and reading bit = 0 when the
  first sample is HIGH, must recover exactly 0x4D.
