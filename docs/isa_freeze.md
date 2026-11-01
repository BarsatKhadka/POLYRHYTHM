# ISA v2 freeze (checklist A16)

Status: FROZEN at tag `isa-v2`. All ISA-changing A-items are merged; later changes
to the instruction set require written justification + a full regression pass.

## What the frozen v2 ISA is

Single source of truth: `lib/isa/isa.ml` (the assembler/disassembler, the emulator
decode, and the Hardcaml RTL decoder all derive from it; `docs/isa_reference.md` is
generated from it and the `test/isaref` drift test fails CI on divergence).

**8 opcodes**, 32-bit word `[31:28] op · [27:24] pin · [23:16] flags · [15:0] operand`:

| op | verb | since | notes |
|----|------|-------|-------|
| 0 | LOAD | v1 | load 16-bit immediate into the accumulator |
| 1 | SET | v1 | drive pin to 0/1/Z after an optional delay; `chain`; `SET cfg` (flags[7]) sets shift dir/width |
| 2 | SHIFT | v1 | shift the accumulator one bit onto a pin (LSB/MSB-first, configurable width) |
| 3 | SETC | v1 | load a loop counter |
| 4 | BRNZ | v1 | branch while counter nonzero, decrementing |
| 5 | BRPIN | v1 | branch on a (synchronized) pin level |
| 6 | WAITPIN | v1 | stall until a pin reaches a level (advances the time cursor) |
| 7 | **SETM** | **v2** | SETM family — `flags[1:0]`=mode, `flags[5:4]`=kind |

**SETM family (op 7)** — the v2 additions, distinguished by `flags[5:4]` (kind):
- `kind=00` **OUTPUT** (A2): atomic multi-pin masked write. `operand`=pin mask,
  accumulator=per-pin values, `flags[1:0]`=drive mode (00 DRIVE / 10 HiZ release).
- `kind=01` **SAMPLE** (A3): wait the accumulator's delay, then capture
  `pin_in & operand` into the RX path.
- `kind=10` **TSTAMP** (A3): arm the edge-capture unit on the one-hot `operand` pin;
  `flags[0]`=rising?; latches the time base on that edge.
- `kind=11` **RXLD** (v2.1, A10/B8): pop the RX FIFO head into the accumulator, so
  received data re-enters the datapath — to retransmit (an on-chip bridge) or
  compare-and-branch on it. This was the last reserved SETM kind; it is a post-freeze
  v2.1 addition made under the change-control policy below (written rationale here +
  full regression green: fuzz 3000 / execsim / v2equiv 0-mismatch / isaref drift /
  A1-A13 testbenches, plus `test/bridge` + `rtl/pe_soc_bridge_tb.v`). Retag `isa-v2.1`.

The 32-bit time base (A1) and the two-flop input synchronizers (A6) are datapath
widths/structure, not ISA encoding changes, so they do not alter the word layout.
Hardware threads (A8) replicate the sequencer and add an arbiter/ownership at the
SoC level — they do **not** change the ISA (all threads run the same frozen v2 ISA).

## Change-control policy (post-freeze)

1. Any new opcode, flag bit, or field-reinterpretation needs a written rationale in a
   design note (as A2/A3 had) and sign-off.
2. The full regression must pass before and after: `dune build @runtest` (unit +
   stress + breadth + fuzz + coverage + a3emu/a8emu + isaref drift) AND the RTL
   testbenches (`rtl/pe_soc_*_tb.v`) AND the formal suite (`formal/*`).
3. `docs/isa_reference.md` is regenerated (`dune exec ./tools/isa_doc/isa_doc.exe`)
   and the `test/isaref` drift test must stay green — the doc can never drift from
   `lib/isa/isa.ml`.
4. Reserved encodings kept free for future growth: `flags[5:4]=11` (SETM kind),
   `flags[1:0]=01/11` (drive mode), and opcodes are exhausted (0..7) — a 9th verb
   would require widening `op`, a breaking change needing explicit justification.

## Freeze baseline

Tagged `isa-v2` at the commit where A1/A2/A3 (ISA-affecting) are merged and the full
regression is green (fuzz 3000 / execsim / breadth 16+9+5+3 / coverage 33 / a3emu /
a8emu / isaref drift / the RTL testbenches / the formal proofs). See `git show isa-v2`.
