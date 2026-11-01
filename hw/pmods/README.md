# PE-Chip Pmod designs (checklist H5)

KiCad 7 schematics for the four external-parts Pmods that adapt
`tt_um_barsat_pe_chip` to physical buses. These realise the "external parts per
protocol" column of the pin-and-Pmod map (**C10**) as actual schematic capture.

| Pmod | File | Netlist | Doc | Serves |
|---|---|---|---|---|
| USB low-speed front-end | `usb_ls.kicad_sch` | `usb_ls.net` | `usb_ls.md` | C5 |
| 10BASE-T TX/RX front-end | `eth_10baset.kicad_sch` | `eth_10baset.net` | `eth_10baset.md` | C6 |
| I2C pull-ups (+opt level-shift) | `i2c_pullup.kicad_sch` | `i2c_pullup.net` | `i2c_pullup.md` | I2C |
| 4-ch level shifter (BSS138) | `level_shift.kicad_sch` | `level_shift.net` | `level_shift.md` | 3.3↔5 V |

## Tiny Tapeout Pmod connector

Each Pmod mates with a **TT standard 2×6 (12-pin) 0.1″** Pmod header. The TT demo
board exposes `uo_out[7:0]` on one Pmod and the bidirectional `uio[7:0]` bank on
another. All four designs here use the **`uio` (bidirectional) Pmod**, since USB,
Ethernet, I2C and the level-shifter all live on `uio` per `docs/architecture.md` §9
(I2C/SWD/USB/CAN are the turnaround protocols that need the tri-statable pins).

TT bidir-Pmod header pin order (`J1` in every schematic):

| Hdr pin | Net | Hdr pin | Net |
|---|---|---|---|
| 1 | uio[0] (pin8)  | 7  | uio[4] (pin12) |
| 2 | uio[1] (pin9)  | 8  | uio[5] (pin13) |
| 3 | uio[2] (pin10) | 9  | uio[6] (pin14) |
| 4 | uio[3] (pin11) | 10 | uio[7] (pin15) |
| 5 | GND            | 11 | GND |
| 6 | VCC (3V3)      | 12 | VCC (3V3) |

## Pin map — Pmod pin → chip pin → signal → external part

All chip pins trace to `info.yaml` `pinout:` (`uio[0..7]` = `pin8..pin15`, driven as
protocol outputs with `uio_oe = 0xFF` in the shipped RTL). The `uio` pin → signal
assignments below are **this collection's convention** (the RTL names them generically
`pin8..pin15`); they are consistent across the four Pmods so only one plugs in at a time.

### USB-LS (`usb_ls`)
| Pmod J1 pin | Chip pin | info.yaml | Signal | External part |
|---|---|---|---|---|
| 1 | uio[0] | pin8 | USB D+ | R1 27 Ω series → J2.D+; D1 ESD |
| 2 | uio[1] | pin9 | USB D- | R2 27 Ω series → J2.D-; **R3 1.5 kΩ pull-up to 3V3 (low-speed)**; D2 ESD |
| 5/11 | — | — | GND | ground |
| 6/12 | — | — | 3V3 | R3 pull-up, ESD ref |

### 10BASE-T (`eth_10baset`)
| Pmod J1 pin | Chip pin | info.yaml | Signal | External part |
|---|---|---|---|---|
| 1 | uio[0] | pin8  | TX+ drive | U1 diff driver → R1 49.9 Ω → T1 primary |
| 2 | uio[1] | pin9  | TX- drive | U1 diff driver → R2 49.9 Ω → T1 primary |
| 3 | uio[2] | pin10 | RX in | U2 comparator out (RX pair → T1 → R3 100 Ω term → U2) |
| 5/11 | — | — | GND | ground |
| 6/12 | — | — | 3V3 | driver/comparator supply |

### I2C pull-up (`i2c_pullup`)
| Pmod J1 pin | Chip pin | info.yaml | Signal | External part |
|---|---|---|---|---|
| 1 | uio[0] | pin8 | SDA | **R1 4.7 kΩ pull-up to 3V3**; opt Q1 BSS138 + R3 to 5 V |
| 2 | uio[1] | pin9 | SCL | **R2 4.7 kΩ pull-up to 3V3**; opt Q2 BSS138 + R4 to 5 V |
| 5/11 | — | — | GND | ground |
| 6/12 | — | — | 3V3 | pull-up rail |

### Level-shift (`level_shift`)
| Pmod J1 pin | Chip pin | info.yaml | Signal | External part |
|---|---|---|---|---|
| 1 | uio[0] | pin8  | ch0 LV | Q1 BSS138 + R1/R2 10 kΩ → HV0 |
| 2 | uio[1] | pin9  | ch1 LV | Q2 BSS138 + R3/R4 10 kΩ → HV1 |
| 3 | uio[2] | pin10 | ch2 LV | Q3 BSS138 + R5/R6 10 kΩ → HV2 |
| 4 | uio[3] | pin11 | ch3 LV | Q4 BSS138 + R7/R8 10 kΩ → HV3 |
| 5/11 | — | — | GND | ground |
| 6/12 | — | — | 3V3 | LV rail + BSS138 gates |

## Validation

`kicad-cli` is **not installed** in this environment, so these are validated by a
Python check (`tools/validate_and_netlist.py`): every `.kicad_sch` has balanced
parentheses, a top-level `kicad_sch` token, and round-trips through an S-expression
reader. The same script **derives each `.net`** by matching every `(global_label)`
anchor to a component pin coordinate — all four files report **0 dangling labels**,
confirming every named net actually lands on a pin. Regenerate with:

```
python3 -I tools/gen_pmods.py            # write the four .kicad_sch
python3 -I tools/validate_and_netlist.py # validate + emit the four .net
```

The schematics are self-contained: all symbols live in each file's `(lib_symbols)`
block, so they open without any external KiCad symbol library.

## Scope (honest)

**Schematic capture only.** No PCB layout, no footprint placement, no copper, no
Gerbers — and nothing fabricated. Part numbers (ESD9B5, H1102, LMV7219, BSS138) are
representative choices to document intent, not a qualified BOM. Realising a board is
out of H5's scope; H5 is "KiCad schematics in the repo, matching the pin map (C10)."
