# 10BASE-T Pmod (Ethernet TX/RX front-end)

**File:** `eth_10baset.kicad_sch` · **Netlist:** `eth_10baset.net` · Checklist **H5** (serves **C6**).

## What it does
Gives the chip's 10BASE-T Manchester TX path (ROADMAP **C6** / `docs/architecture.md`
§8: 10 Mb/s Manchester, link pulses, preamble/SFD, CRC32) a transformer-isolated
twisted-pair interface. The chip drives a differential TX pair on two `uio` pins; a line
driver and pulse transformer put it on the wire. The RX pair returns through the
transformer into a comparator that squares it to a single logic input the chip can
timestamp.

**Honest scope (matches the docs):** 10BASE-T **TX is in scope**; **RX is not** fully in
scope — RX needs clock recovery from edge timestamps (ROADMAP B1/A3). The Pmod provides
the RX analog front-end (magnetics + comparator → one `uio` input) so the recovery work
can be done on-chip later, but it does not itself recover the clock.

## Chip pins (TT bidir / `uio` Pmod)
| Signal | Chip pin | info.yaml | Pmod hdr pin |
|---|---|---|---|
| TX+ (drive) | `uio[0]` | `pin8`  | J1.1 |
| TX- (drive) | `uio[1]` | `pin9`  | J1.2 |
| RX in (from comparator) | `uio[2]` | `pin10` | J1.3 |
| GND | — | — | J1.5, J1.11 |
| 3V3 | — | — | J1.6, J1.12 |

TX± are a driven differential pair; RX comes back single-ended after the comparator, so
it costs one input, not two.

## Parts list (BOM)
| Ref | Value | Part | Role |
|---|---|---|---|
| U1 | DiffDriver | e.g. RS-485/line driver | TX± differential drive from uio[0]/uio[1] |
| R1,R2 | 49.9 Ω | 0402 R | TX source termination into primary |
| T1 | H1102-class | 1:1 Ethernet pulse transformer (magnetics) | isolation + common-mode choke |
| R3 | 100 Ω | 0402 R | RX differential termination across secondary |
| U2 | LMV7219 | fast comparator | squares RX pair → logic level for uio[2] |
| J1 | TT Pmod 2×6 | 0.1″ header | mates to demo-board `uio` Pmod |
| J2 | RJ45 MagJack | 8-pin | TD+/TD-/RD+/RD- to twisted pair |

Signal chain (from `eth_10baset.net`): `uio[0]/uio[1]` → U1 → R1/R2 → T1 primary →
RJ45 `TD±`; RJ45 `RD±` → T1 → R3 term → U2 → `uio[2]`. A MagJack with integrated
magnetics may replace T1.

## Scope
Schematic capture only — no PCB layout, no footprints placed, not fabricated.
