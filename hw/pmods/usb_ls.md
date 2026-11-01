# USB-LS Pmod (low-speed USB device front-end)

**File:** `usb_ls.kicad_sch` · **Netlist:** `usb_ls.net` · Checklist **H5** (serves **C5**).

## What it does
Adapts the chip's push-pull-with-turnaround USB bit engine (ROADMAP **C5**: NRZI,
bit-stuff/destuff, SYNC/EOP/PID, CRC5/16) to a physical low-speed (1.5 Mb/s) USB
device port. The chip drives `D+`/`D-` directly on two `uio` pins; this Pmod adds the
series resistors, the low-speed `D-` pull-up that announces the device to the host, and
ESD clamps at the connector.

## Chip pins (TT bidir / `uio` Pmod)
| Signal | Chip pin | info.yaml | Pmod hdr pin |
|---|---|---|---|
| USB D+ | `uio[0]` | `pin8`  | J1.1 |
| USB D- | `uio[1]` | `pin9`  | J1.2 |
| GND    | —        | —       | J1.5, J1.11 |
| 3V3    | —        | —       | J1.6, J1.12 |

`uio[0..1]` are the first two of the tri-statable bidirectional pins the architecture
reserves for turnaround protocols (I2C/SWD/USB/CAN, `docs/architecture.md` §9). D+ vs D-
assignment is this Pmod's convention; `uio_oe` is `0xFF` in the shipped RTL, so true USB
turnaround (`SET pin,Z`) is a C5 RTL item, not a board change.

## Parts list (BOM)
| Ref | Value | Part | Role |
|---|---|---|---|
| R1 | 27 Ω | 0402 R | D+ series termination |
| R2 | 27 Ω | 0402 R | D- series termination |
| R3 | 1.5 kΩ | 0402 R | **D- pull-up to 3V3 → low-speed** (full-speed would pull D+) |
| D1 | ESD9B5 | TVS diode | D+ ESD clamp to GND |
| D2 | ESD9B5 | TVS diode | D- ESD clamp to GND |
| J1 | TT Pmod 2×6 | 0.1″ header | mates to demo-board `uio` Pmod |
| J2 | USB micro-B | 4-pin | VBUS / D- / D+ / GND |

ESD note: place D1/D2 as close to J2 as possible; the 27 Ω series Rs sit between the TVS
and the chip so clamp current does not flow through the pads. Low vs full speed is set by
*which* line R3 pulls up (here D- = low speed). VBUS is not consumed by the chip.

## Scope
Schematic capture only — no PCB layout, no footprints placed, not fabricated.
