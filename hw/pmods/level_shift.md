# Level-shift Pmod (4-channel bidirectional 3.3 V ↔ 5 V)

**File:** `level_shift.kicad_sch` · **Netlist:** `level_shift.net` · Checklist **H5**.

## What it does
The TT chip runs at 3.3 V. Many target buses/peripherals (5 V I2C, 1-Wire, legacy TTL)
need 5 V signalling. This Pmod is the standard BSS138 bidirectional translator on four
channels, so open-drain *and* push-pull signals cross the 3.3 V ↔ 5 V boundary in either
direction without a dedicated direction pin.

## Chip pins (TT bidir / `uio` Pmod)
| Channel | Chip pin (LV, 3.3 V) | info.yaml | Pmod hdr pin | HV (5 V) net |
|---|---|---|---|---|
| ch0 | `uio[0]` | `pin8`  | J1.1 | HV0 (J2.1) |
| ch1 | `uio[1]` | `pin9`  | J1.2 | HV1 (J2.2) |
| ch2 | `uio[2]` | `pin10` | J1.3 | HV2 (J2.3) |
| ch3 | `uio[3]` | `pin11` | J1.4 | HV3 (J2.4) |
| GND | — | — | J1.5, J1.11 | J3.2, J3.4 |
| 3V3 (LV rail) | — | — | J1.6, J1.12 | — |
| 5V (HV rail) | — | — | — | J3.1, J3.3 |

Channels sit on `uio[0..3]` so this Pmod stacks cleanly with the I2C Pmod's convention
(SDA=uio0, SCL=uio1). Any `uio` bits can be used — the four lowest are the convention.

## Parts list (BOM)
| Ref | Value | Part | Role |
|---|---|---|---|
| Q1–Q4 | BSS138 | SOT-23 NMOS | one per channel, gate tied to the 3.3 V LV rail |
| R1,R3,R5,R7 | 10 kΩ | 0402 R | LV-side pull-ups to 3V3 (one per channel) |
| R2,R4,R6,R8 | 10 kΩ | 0402 R | HV-side pull-ups to 5V (one per channel) |
| J1 | TT Pmod 2×6 | 0.1″ header | mates to demo-board `uio` Pmod (LV side) |
| J2 | HV signal hdr | 4-pin | HV0..HV3 |
| J3 | HV power hdr | 4-pin | 5V / GND |

Per channel (from `level_shift.net`): BSS138 source = LV net (`uio[n]`), drain = HV net,
gate = 3V3; 10 kΩ pull-ups on both sides. Classic topology: LV→HV passes through the
body diode then the FET turns on; HV→LV pulls the gate–source on. 10 kΩ suits
general-purpose / I2C-speed signals; use lower values for faster edges.

## Scope
Schematic capture only — no PCB layout, no footprints placed, not fabricated.
