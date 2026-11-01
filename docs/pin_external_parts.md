# PE-Chip — pin & external-parts map, per protocol (checklist C10)

One table listing, for each of the ~41 emulated protocols: the **chip pins** it
uses, the **external parts** a physical bus needs (pull-ups, series R, magnetics,
transceivers, level-shift), and the **Pmod** from `hw/pmods/` that realises those
parts. This is the physical-wiring companion to the breadth evidence in
`docs/verification_dashboard.md`.

## How to read the pin column (honesty first)

The shipped RTL names its I/O **generically** — `info.yaml` `pinout:` is:

| Bank | info.yaml | RTL name | Fixed? |
|---|---|---|---|
| inputs `ui[0..3]` | `host_sck`, `host_mosi`, `host_cs_n`, `run` | host SPI load port + run strobe | **yes, fixed** |
| outputs `uo[0..7]` | `pin0`..`pin7` | protocol output pins 0–7 | generic |
| bidir `uio[0..7]` | `pin8`..`pin15` | protocol pins 8–15, `uio_oe = 0xFF` | generic (all driven out in shipped RTL) |

So **only the four host pins are fixed in silicon**; every protocol's data/clock
line is a *firmware convention* mapped onto the generic `pin0..pin15`. The
assignments below follow the conventions already used by the captures
(`tools/captures/gen_captures.ml`: UART→pin0, SPI SCK→pin0/MOSI→pin1), the DSL
tests (`test/dsl`), and the Pmod collection (`hw/pmods/README.md`: the four Pmods
all use the `uio` bidirectional bank, because the turnaround/open-drain buses need
tri-statable pins). Turnaround / open-drain / differential buses are placed on the
`uio[*]` (`pin8..pin15`) bank; push-pull outputs on `uo[*]` (`pin0..pin7`).

**External parts are what a real bus needs off-chip**; PE-Chip drives CMOS 3.3 V
push-pull (or Hi-Z for turnaround). Where no Pmod exists in `hw/pmods/`, the part
is named as an off-board component (e.g. a CAN transceiver) — only four Pmods are
captured as schematics (`usb_ls`, `eth_10baset`, `i2c_pullup`, `level_shift`).

## The table

| # | Protocol | Suite / evidence | Chip pin(s) → signal | External parts (off-chip) | Pmod (`hw/pmods/`) |
|---:|---|---|---|---|---|
| 1 | UART | C1 `uart_stress`, `test/dsl`, capture `uart_0x53` | pin0 TX, pin1 RX (RXLD) | none (3.3 V TTL); RS-232 needs a transceiver | `level_shift` (opt, 5 V) |
| 2 | SPI | C2 `spi_stress`, `test/dsl`, capture `spi_0xA5` | pin0 SCK, pin1 MOSI, pin2 MISO(in), pin3 CS# | none | — |
| 3 | QSPI | C4 (`QSPI flash read`) | pin0 SCK, pin1–4 IO0–IO3, pin5 CS# | opt series R on lanes | — |
| 4 | I2C | C3 `i2c_stress`, `test/dsl`, capture `i2c_0x48` | pin8 SDA, pin9 SCL (open-drain) | 2× 4.7 kΩ pull-up to 3V3 | `i2c_pullup` |
| 5 | SMBus / PEC | C4 (`SMBus PEC`) | pin8 SDA, pin9 SCL | pull-ups (SMBus uses higher R, ~10 kΩ) | `i2c_pullup` |
| 6 | JTAG | `test/dsl`, `c158a36` | pin0 TCK, pin1 TDI, pin2 TMS, pin3 TDO(in) | none | — |
| 7 | SWD | `breadth` | pin8 SWDIO (bidir), pin9 SWCLK | pull-up on SWDIO (opt) | `i2c_pullup` (pull-up) / `level_shift` |
| 8 | 1-Wire | `test/dsl`, `breadth4` | pin8 DQ (open-drain, bidir) | 4.7 kΩ pull-up to 3V3 | `i2c_pullup` (pull-up) |
| 9 | 1-Wire overdrive | `breadth4` | pin8 DQ (open-drain, bidir) | 4.7 kΩ pull-up (lower for overdrive) | `i2c_pullup` |
| 10 | HDQ | `breadth4` | pin8 HDQ (single-wire, open-drain) | pull-up to 3V3 | `i2c_pullup` |
| 11 | WS2812 | `test/dsl`, capture `ws2812_bits` | pin0 DIN | 3V3→5 V level shift, series R (~330 Ω), reservoir cap | `level_shift` |
| 12 | WS2811 | `breadth` | pin0 DIN | level shift to 5 V, series R | `level_shift` |
| 13 | APA102 / SK9822 | `breadth` | pin0 CKI, pin1 SDI | level shift to 5 V (clocked) | `level_shift` |
| 14 | Servo (RC PWM) | `breadth`, capture `servo_90deg` | pin0 PWM | none (direct to servo signal) | — |
| 15 | PWM | `breadth` | pin0 PWM | MOSFET/gate driver for a power load | — |
| 16 | Stepper | `breadth` | pin0–pin3 phase A/B/Ā/B̄ | stepper driver (e.g. A4988) | — |
| 17 | DShot (ESC) | `breadth` | pin0 signal | none (direct to ESC) | — |
| 18 | IR-NEC | `breadth` | pin0 → IR LED | NPN/series R LED driver, 38 kHz carrier | — |
| 19 | RC5 | `breadth` | pin0 → IR LED | IR LED driver (36 kHz) | — |
| 20 | Sony SIRC | `breadth3` | pin0 → IR LED | IR LED driver (40 kHz) | — |
| 21 | SENT (SAE J2716) | `breadth` | pin0 SENT | receiver-side pull-up | — |
| 22 | CAN | `breadth`, `breadth2` (+stuffing) | pin8 CTX, pin9 CRX (bidir) | CAN transceiver (TJA1050/MCP2551) + 120 Ω term | external transceiver |
| 23 | LIN | `breadth2` | pin8 TX, pin9 RX | LIN transceiver (TJA1021) + Vbat pull-up | external transceiver |
| 24 | DMX512 | `breadth`, `breadth2` | pin8 drive, pin9 DE/RE | RS-485 transceiver (MAX485) + 120 Ω term | external transceiver |
| 25 | 9-bit UART / multidrop | `breadth` (`UART-9b`) | pin0 TX, pin1 RX | RS-485 transceiver for multidrop / level shift | `level_shift` |
| 26 | MIDI | `breadth2` | pin0 TX | 220 Ω series; opto-isolator (6N138) at the receiver (current loop) | — |
| 27 | SDI-12 | `breadth2` | pin8 DATA (3-state) | 5 V level shift / line driver | `level_shift` |
| 28 | I2S | `breadth2` | pin0 SCK, pin1 WS/LRCLK, pin2 SD | none | — |
| 29 | PS/2 | `breadth2` | pin8 CLK, pin9 DATA (open-collector, bidir) | pull-ups to 5 V + 3V3↔5 V level shift | `level_shift` + `i2c_pullup` |
| 30 | Wiegand | `breadth2` | pin8 D0, pin9 D1 (open-collector) | pull-ups to 5–12 V + level shift | `level_shift` + `i2c_pullup` |
| 31 | DCC (model railway) | `breadth2` | pin0, pin1 (H-bridge drive) | H-bridge booster (LMD18200) to track | — |
| 32 | Gray-code bus | `breadth` (`Gray-bus`) | pin0–pin3 parallel | none | — |
| 33 | Triac (phase control) | `breadth` | pin0 gate | opto-triac (MOC3021) + gate R + snubber + zero-cross in | — |
| 34 | BMC / S/PDIF | `breadth` (`BMC`) | pin0 | 75 Ω coax coupling, or TOSLINK optical driver | — |
| 35 | DHT22 | `breadth3` | pin8 DATA (open-drain, bidir) | 10 kΩ pull-up to 3V3 | `i2c_pullup` |
| 36 | N64 / GC joybus | `breadth3` | pin8 DATA (single-wire, open-drain) | 1 kΩ pull-up to 3V3 | `i2c_pullup` |
| 37 | HX711 (ADC) | `breadth3` | pin0 PD_SCK, pin1 DOUT(in) | none (ADC module on board) | — |
| 38 | TM1637 (display) | `breadth3` | pin8 CLK, pin9 DIO (2-wire, open-drain) | pull-ups to 3V3/5 V | `i2c_pullup` |
| 39 | 3-wire shared-data SPI | `breadth4` | pin0 SCK, pin8 SDIO (bidir), pin3 CS# | series R on the shared data line | `level_shift` (opt) |
| 40 | USB low-speed | C5, `hw/pmods/usb_ls` | pin8 D+, pin9 D− | 27 Ω series each; 1.5 kΩ pull-up on D− to 3V3; ESD diodes | **`usb_ls`** |
| 41 | 10BASE-T Ethernet | C6, `hw/pmods/eth_10baset` | pin8 TX+, pin9 TX−, pin10 RX | diff driver + 49.9 Ω + isolation magnetics (T1) + 100 Ω term + RX comparator | **`eth_10baset`** |
| 42 | Manchester (sealed) | D3 `test/sealed` | pin0 | none (or line driver for distance) | — |

(42 rows; "~41" in the dashboard counts the deduplicated protocol families — CAN
appears twice above as CAN and CAN-with-bit-stuffing, DMX512 twice across the two
breadth suites, 1-Wire twice as standard/overdrive.)

## Cross-checks

- **info.yaml:** every chip pin above resolves to an `info.yaml` `pinout:` entry
  (`uo[0..7]`=`pin0..pin7`, `uio[0..7]`=`pin8..pin15`, `ui[0..3]`= the fixed host
  port). No pin outside that map is used.
- **Pmods:** the four Pmod names match `hw/pmods/README.md` and its per-Pmod pin
  tables (`usb_ls`, `eth_10baset`, `i2c_pullup`, `level_shift`); those tables place
  all four on the `uio` bank, consistent with the turnaround/open-drain column here.
- **Scope (honest):** external part numbers (TJA1050, MAX485, MOC3021, 6N138, …)
  are representative datasheet-grade choices documenting intent, not a qualified
  BOM, and only four of them are captured as KiCad schematics (H5). Protocols whose
  Pmod column reads "external transceiver" need a part that is **not** in
  `hw/pmods/` yet; that is called out rather than implied.
