# PE-Chip — protocol × role × status (checklist C8)

Honest current state of each protocol by role. **Controller/emitter** = PE-Chip drives the bus / sources
the waveform; **Target/recognizer** = PE-Chip responds to or decodes an externally-driven bus.
✅ = passing test today · 🟡 = partial · ⬜ = not yet. (The fully CI-generated version is checklist I1;
this is the hand-maintained seed.)

v1 is predominantly a controller/emitter. The recognition direction is proven for the generic
emit/recognize pair (`test/bidir`, `test/recognize`) and demonstrated on chip for an externally-clocked
SPI byte; per-protocol target roles land with hardware threads (A8) and input appointments (A3).

| Protocol | Controller / emitter | Target / recognizer | Test |
|---|---|---|---|
| UART | ✅ TX | 🟡 RX by inference (`test/infer`), baud recovery | `test/emu`, `test/infer` |
| SPI | ✅ controller | 🟡 recognizer firmware recovers an externally-clocked byte | `test/emu`, `test/recognize`, `test/execsim` |
| I²C | ✅ controller (+clock-stretch, ACK/NACK branch) | ⬜ target | `test/protocols`, `test/sampling` |
| JTAG | ✅ TAP drive | ⬜ | `test/protocols` |
| SWD | ✅ | ⬜ | `test/breadth` |
| PS/2 | ✅ (host sample) | ✅ device (drives clk+data) | `test/protocols`, `test/breadth2` |
| WS2812 / WS2811 | ✅ emit | n/a (output-only LED) | `test/protocols`, `test/breadth` |
| 1-Wire | ✅ | ⬜ slave | `test/protocols` |
| Manchester (sealed) | ✅ | ✅ decoded | `test/sealed` |
| CAN | ✅ bit-stream + bit-stuffing | ⬜ arbitration/target | `test/breadth`, `test/breadth2` |
| Servo / DShot / IR-NEC / PWM | ✅ emit | n/a / 🟡 (IR decode is oracle-side) | `test/breadth` |
| SENT / biphase-mark / RC5 | ✅ emit | n/a | `test/breadth` |
| Gray bus / stepper / triac / APA102 | ✅ | n/a | `test/breadth` |
| 9-bit UART / Modbus / DMX512 | ✅ emit | 🟡 DMX512-rx framing | `test/breadth`, `test/breadth2` |
| LIN / MIDI / SDI-12 / I2S / Wiegand / DCC | ✅ emit | ⬜ | `test/breadth2` |

**Summary:** controller/emitter is complete for the ~33 demonstrated protocols; target roles exist for
PS/2 device and Manchester, with SPI/UART recognition demonstrated generically. The target-role matrix
fills in under A8 (threads) + A3 (input appointments) + C2/C3 (complete SPI/I²C both roles). Only
protocols that physically have two roles are expected to show both; output-only signalling (LED strips,
servo, IR emit) has no target role (marked n/a).
