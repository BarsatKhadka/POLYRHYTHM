# PE-Chip ISA reference

<!-- GENERATED FILE -- do not edit by hand.
     Source of truth: lib/isa/isa.ml. Regenerate with:
       dune exec ./tools/isa_doc/isa_doc.exe > docs/isa_reference.md
     The isaref drift test (test/isaref) fails CI if this file and the
     Isa definition ever disagree. -->

The instruction set is frozen: 9 verbs, one 32-bit SRAM word per instruction. Every table below is derived from the `Isa` module, so the assembler, the emulator decode, the Hardcaml RTL decoder and this manual cannot drift.

## Word layout

| Field | Bit range | Width |
|-------|-----------|-------|
| `op` | [31:28] | 4 |
| `pin` | [27:24] | 4 |
| `flags` | [23:16] | 8 |
| `operand` | [15:0] | 16 |

## Flag bits (within `flags[7:0]`)

| Bit | Meaning |
|-----|---------|
| flags[7] | `is_cfg` -- SET targets a config register |
| flags[3] | `chain` -- group with the next pin update |
| flags[2] | `ctr_sel` -- select counter c0/c1 (SETC/BRNZ) |
| flags[1:0] | `value` -- SET drive level |
| flags[0] | `level` -- BRPIN/WAITPIN polarity |

## SET drive values (`flags[1:0]`)

| Value | Bits | Symbol |
|-------|------|--------|
| `Low` | 00 | 0 |
| `High` | 01 | 1 |
| `HiZ` | 10 | Z |

## Opcodes

| Mnemonic | op | Operands | Semantics |
|----------|----|----------|-----------|
| `LOAD` | 0000 (0) | operand = imm[15:0] | Load a 16-bit immediate into the accumulator (shift source / constants). |
| `SET` | 0001 (1) | pin, value in {0,1,Z}, ?delay, ?chain | Drive pin to a logic value (0, 1 or Hi-Z) after an optional delay; chain groups simultaneous pin updates. |
| `SHIFT` | 0010 (2) | pin, ?delay, ?chain | Shift the accumulator one bit out onto pin, with optional delay and chaining. |
| `SETC` | 0011 (3) | counter c0/c1, n | Load loop counter c0 or c1 with an iteration count. |
| `BRNZ` | 0100 (4) | counter c0/c1, target | Branch to target while the selected counter is nonzero, decrementing it. |
| `BRPIN` | 0101 (5) | pin, level, target | Branch to target when pin currently matches level. |
| `WAITPIN` | 0110 (6) | pin, level | Stall the sequencer until pin reaches level. |
| `SETM` | 0111 (7) | operand = mask[15:0], flags[1:0] = mode (Drive/HiZ); accumulator = per-pin values | Atomic multi-pin write (A2): drive every masked pin to its staged accumulator bit on a single cycle, with no observable intermediate state; mode selects active drive or HiZ release of the masked bidirectional pins. |
| `CRC` | 1000 (8) | flags[1:0] = mode: 0 INIT, 1 FEED (fold accumulator[7:0]), 2 READ (accumulator <- CRC) | Arithmetic coprocessor (CRC16-USB), off the appointment fire path: INIT resets the CRC, FEED folds the low byte of the accumulator in (LSB-first), READ writes the finished CRC back to the accumulator to be shifted out. Zero-jitter is unaffected (no appointment, no time advance). |

## Representative encodings

Field groups below are `op pin flags operand` (high to low).

| Mnemonic | Builder call | Binary | Hex | Disassembly |
|----------|--------------|--------|-----|-------------|
| `LOAD` | `load 42` | `0000 0000 00000000 0000000000101010` | `0x0000002A` | `LOAD 42` |
| `SET` | `set ~pin:3 High` | `0001 0011 00000001 0000000000000000` | `0x13010000` | `SET p3, 1` |
| `SHIFT` | `shift ~pin:3 ()` | `0010 0011 00000000 0000000000000000` | `0x23000000` | `SHIFT p3` |
| `SETC` | `setc ~counter:0 5` | `0011 0000 00000000 0000000000000101` | `0x30000005` | `SETC c0, 5` |
| `BRNZ` | `brnz ~counter:0 ~target:7` | `0100 0000 00000000 0000000000000111` | `0x40000007` | `BRNZ c0, ->7` |
| `BRPIN` | `brpin ~pin:3 ~level:1 ~target:7` | `0101 0011 00000001 0000000000000111` | `0x53010007` | `BRPIN p3, 1, ->7` |
| `WAITPIN` | `waitpin ~pin:3 ~level:1` | `0110 0011 00000001 0000000000000000` | `0x63010000` | `WAITPIN p3, 1` |
| `SETM` | `setm ~mask:0x0003 ~mode:Drive ()` | `0111 0000 00000000 0000000000000011` | `0x70000003` | `SETM mask=0x0003 DRIVE` |
| `CRC` | `crc ~mode:crc_feed` | `1000 0000 00000001 0000000000000000` | `0x80010000` | `CRC FEED` |

