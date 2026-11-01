# PE-Chip protocol captures (checklist H7)

Logic-analyzer captures judges can open directly — one `.vcd` per protocol, produced
by running the real firmware on the emulator and dumping the pin waveform (the same
waveform the decoders/oracles verify). **No tooling to install:** open each file in
**PulseView** (`File → Import → Value Change Dump`) or **GTKWave** (`gtkwave x.vcd`).

Regenerate: `dune exec ./tools/captures/gen_captures.exe -- docs/captures`
(add protocols in `tools/captures/gen_captures.ml`).

| file | protocol | pins | payload |
|---|---|---|---|
| `uart_0x53.vcd` | UART 8N1 TX | TX | byte 0x53 |
| `spi_0xA5.vcd` | SPI mode-0 | SCK, MOSI | byte 0xA5 |
| `ws2812_bits.vcd` | WS2812 pulse-width | DIN | 8 bits |
| `servo_90deg.vcd` | Servo PWM | PWM | one pulse |

Note on format: these are VCD, which PulseView imports natively. Native sigrok `.sr`
session files would need `sigrok-cli` (not in the build environment here); the VCD set
covers the "open in PulseView" goal. The generator emits one capture per listed
protocol and is trivially extended to the full breadth set.
