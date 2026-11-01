# I2C pull-up Pmod (+ optional level-shift)

**File:** `i2c_pullup.kicad_sch` · **Netlist:** `i2c_pullup.net` · Checklist **H5**.

## What it does
I2C is open-drain: the chip only ever drives low or releases (`SET pin,1` = release in
open-drain mode, `docs/architecture.md` §9 / `docs/i2c-test.md`). The bus needs external
pull-ups to idle high — this Pmod supplies the 4.7 kΩ SDA/SCL pull-ups to 3V3. An
**optional** BSS138 section translates to a 5 V I2C bus (leave DNP for a 3.3 V bus).

## Chip pins (TT bidir / `uio` Pmod)
| Signal | Chip pin | info.yaml | Pmod hdr pin |
|---|---|---|---|
| SDA | `uio[0]` | `pin8`  | J1.1 |
| SCL | `uio[1]` | `pin9`  | J1.2 |
| GND | — | — | J1.5, J1.11 |
| 3V3 | — | — | J1.6, J1.12 |

SDA/SCL on `uio[0..1]` matches the architecture putting I2C on the tri-statable `uio`
bank. The RTL already demonstrates clock-stretch re-timing and the ACK branch
(`docs/i2c-test.md`), so this Pmod is the only external part I2C needs for a 3.3 V bus.

## Parts list (BOM)
| Ref | Value | Part | Role | Populate |
|---|---|---|---|---|
| R1 | 4.7 kΩ | 0402 R | SDA pull-up to 3V3 | always |
| R2 | 4.7 kΩ | 0402 R | SCL pull-up to 3V3 | always |
| Q1 | BSS138 | SOT-23 NMOS | SDA 3.3 V↔5 V level-shift | optional |
| Q2 | BSS138 | SOT-23 NMOS | SCL 3.3 V↔5 V level-shift | optional |
| R3 | 4.7 kΩ | 0402 R | SDA pull-up to 5 V (bus side) | optional |
| R4 | 4.7 kΩ | 0402 R | SCL pull-up to 5 V (bus side) | optional |
| J1 | TT Pmod 2×6 | 0.1″ header | mates to demo-board `uio` Pmod | — |
| J2 | I2C bus hdr | 4-pin | 5V / SDA / SCL / GND | — |

For a 3.3 V bus, fit only R1/R2 and wire the bus to the chip-side nets. For a 5 V bus,
fit Q1/Q2/R3/R4: each BSS138 gate ties to 3V3, source = 3.3 V side, drain = 5 V side
(classic I2C translator). 4.7 kΩ suits ~100 kHz standard mode; drop to ~2.2 kΩ for
400 kHz.

## Scope
Schematic capture only — no PCB layout, no footprints placed, not fabricated.
