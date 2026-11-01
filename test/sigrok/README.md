# E12 -- sigrok third-party decoder oracle in CI

Every PE-Chip protocol capture (VCD) is decoded by the **independent `sigrok`
protocol-decoder library** -- decoders written by the sigrok community, not by
us -- and the decoded transaction is asserted against the expected payload. This
is a genuine third-party oracle: a different codebase, in a different language,
reconstructs the bytes from our pin waveform.

```
bash test/sigrok/run_sigrok.sh
```

Prints `PASS`/`FAIL` per protocol and **exits non-zero on any mismatch** (CI-ready).

## Install

macOS / Homebrew (what this environment used):

```
brew install sigrok-cli libsigrokdecode
sigrok-cli --version          # -> sigrok-cli 0.7.2
sigrok-cli -L | grep -i uart  # -> uart  Universal Asynchronous Receiver/Transmitter
```

`libsigrokdecode` ships the Python protocol decoders (uart, spi, i2c, ...). If
`sigrok-cli` is not installed the script prints a clear BLOCKED message and exits
2 without faking a pass.

## Results (sigrok-cli 0.7.2, libsigrokdecode 0.5.3)

| Capture            | sigrok PD | Supported | Decoded | Expected | Result |
|--------------------|-----------|-----------|---------|----------|--------|
| `uart_0x53.vcd`    | `uart`    | yes       | `0x53`  | `0x53`   | PASS   |
| `spi_0xA5.vcd`     | `spi`     | yes       | `0xA5`  | `0xA5`   | PASS   |
| (no I2C capture)   | `i2c`     | yes (PD)  | --      | --       | N/A    |
| `ws2812_bits.vcd`  | `rgb_led_ws281x` | yes (PD) | -- | --   | not asserted |
| `servo_90deg.vcd`  | `pwm`     | yes (PD)  | --      | --       | not asserted |

Exact commands the script runs (import real capture + run the community PD):

```
sigrok-cli -i uart_0x53.vcd -I vcd -P uart:rx=TX:baudrate=50000000 -A uart=rx-data
sigrok-cli -i spi_0xA5.vcd  -I vcd -P spi:clk=SCK:mosi=MOSI       -A spi=mosi-data
```

(The script runs these on *framed* copies -- see below -- but the decoder, mode,
and channel mapping are exactly as shown.)

## Honest notes on protocol coverage

- **UART** -- fully supported and asserted. `uart_0x53.vcd` has one 1-bit channel
  `TX`; VCD timescale is 1 ns, so sigrok derives a 1 GHz sample rate and the
  20 ns/bit cell = 50 Mbaud. 8N1, LSB-first. sigrok decodes `0x53`. PASS.
- **SPI** -- fully supported and asserted. `spi_0xA5.vcd` has `SCK` + `MOSI`.
  Mode-0 (cpol=0, cpha=0), MSB-first, 8-bit words, no CS (the sigrok PD decodes
  on every clock edge when CS is absent). sigrok decodes `0xA5`. PASS.
- **I2C** -- sigrok *has* an `i2c` decoder, but `gen_captures.ml` emits **no I2C
  capture** (there is no SDA/SCL pin mapping in the capture set), so there is
  nothing to decode. Reported as N/A, not faked.
- **WS2812 / servo** -- sigrok has `rgb_led_ws281x` and `pwm` decoders, but these
  captures use *scaled toy timing* (e.g. 8/4 tick pulse widths, not real WS2812
  0.8/0.4 us) and have no single documented expected byte like UART/SPI, so they
  are intentionally **not asserted** here. They remain openable in PulseView.

## Why the captures are "framed" before decoding

`gen_captures.ml` writes **minimal** captures: only the data edges, with no
leading idle and the final clock edge landing exactly on the capture boundary.
sigrok's decoders are edge-driven, so:

- UART needs the line to **idle high** before the start bit and to see a stop bit;
- SPI's first clock edge coincides with sample 0 (no prior sample => not an edge)
  and its last edge is cut off by the capture end -- so only 7 of 8 bits register
  and the decoder emits nothing.

`frame_vcd.py` fixes this by adding **only the line's documented idle level**
before and after the real capture (UART: idle-high TX; SPI: idle-low SCK). It
shifts timestamps and pads idle; it **never changes a captured data edge or
value**. The decoded bytes therefore come entirely from the real waveform our own
oracles verify -- framing just lets the third-party decoder frame it. Both
decodes succeed in true mode-0 with no per-mode fudging.

`frame_vcd.py` runs under `python3 -I` (isolated) and writes framed copies to a
`mktemp` scratch dir that is cleaned up on exit; `docs/captures/*.vcd` are left
untouched.
