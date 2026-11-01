# `pec` — PE-Chip compiler/loader (D1 + H2)

One unified tool that goes from protocol **source** to a **certified loadable
image**, plus a PC CLI that loads that image onto the (Verilated) chip. Before
`pec`, the assembler, disassembler, emulator, DSL and the schedulability
certifier existed as separate pieces with no single command joining them — and
no reusable PC loader. `pec` is that command.

```
source (.pasm)  --asm-->  32-bit words  --certify (A2)-->  PASS  --emit-->  image.hex
                                                            FAIL  --refuse-->  (no image)
image.hex  --pec_load.py-->  SPI load + run on the Verilated chip
```

Everything is a pure function of `lib/isa/isa.ml` (the Layer-0 keystone), so the
assembler, the emulator's decode, the RTL decoder and the docs cannot drift.

## Build / run

```sh
export PATH=/Users/barsat/PE-Chip/_opam/bin:$PATH

# source -> certified loadable image (refuses to emit if not schedulable)
dune exec ./tools/pec/pec.exe -- build tools/pec/examples/uart.pasm -o /tmp/uart.hex

# the other subcommands
dune exec ./tools/pec/pec.exe -- asm     tools/pec/examples/spi.pasm        # -> hex words
dune exec ./tools/pec/pec.exe -- certify tools/pec/examples/spi.pasm        # A2 cert + slack
dune exec ./tools/pec/pec.exe -- dis     /tmp/uart.hex                      # round-trip check
dune exec ./tools/pec/pec.exe -- run     tools/pec/examples/uart.pasm       # emulate + waveform
```

## Subcommands

| command | does |
|---------|------|
| `pec asm <prog.pasm>` | assemble textual assembly to 32-bit hex words (stdout) |
| `pec certify <prog.pasm>` | run the A2 schedulability certificate: print worst-case runway slack + PASS/REJECT (and the offending appointment on failure); **exit nonzero if unschedulable** |
| `pec build <prog.pasm> -o <image.hex>` | assemble **+ certify +** emit a loadable hex image — **REFUSES to write if the certificate fails**, so an emitted image is *always* certified timely (the D1 "certified loadable image") |
| `pec dis <image.hex>` | disassemble back to assembly; each line self-checks `encode(decode w) == w` (round-trip) |
| `pec run <prog.pasm>` | emulate (`Emu.run`) and print the pin waveform / events + RX captures |

## Assembly language (`.pasm`)

One instruction per line; `#` starts a comment; blank lines ignored. Operands
may be separated by spaces or commas. Integers accept decimal or `0x` hex.
A `label:` names the **instruction index** of the next instruction; branch
targets are a label or an integer index.

| mnemonic | form | notes |
|----------|------|-------|
| `LOAD`    | `LOAD n` | stage the shift register / accumulator |
| `SET`     | `SET pP, V [, delay] [chain]` | `V` ∈ `0` \| `1` \| `Z`; drives one pin |
| `SET` cfg | `SET cfgR, imm` | write config register R (0=shift dir, 1=frame width) |
| `SHIFT`   | `SHIFT pP [, delay] [chain]` | emit next shift-register bit on pin P |
| `SETC`    | `SETC cN, count` | load loop counter `cN` (N ∈ 0,1) |
| `BRNZ`    | `BRNZ cN, target` | branch while `cN` ≠ 0, decrement |
| `BRPIN`   | `BRPIN pP, level, target` | branch if pin P reads `level` |
| `WAITPIN` | `WAITPIN pP, level` | stall until pin P reads `level` (reactive) |
| `SETM`    | `SETM mask [, DRIVE\|HIZ] [chain]` | atomic masked multi-pin write |
| `SAMPLE`  | `SAMPLE mask` | capture `pin_in & mask` into the RX stream (delay staged by a preceding `LOAD`) |
| `TSTAMP`  | `TSTAMP pP, rising\|falling` | arm an edge-timestamp watcher on pin P |

Disassembler output is valid `pec asm` input (true source-level round-trip; see
the test).

## Examples (`examples/`)

| file | protocol |
|------|----------|
| `uart.pasm` | UART TX of `0x55` on pin 0, ~434 ticks/bit (115200 baud @ 50 MHz) |
| `spi.pasm` | SPI master: clock out `0xB4` on pin 1 with a clock on pin 0 (short delays — hard runway, still certified) |
| `recognizer.pasm` | UART-RX recogniser (A3 input appointments): `TSTAMP` the start edge on pin 6, `SAMPLE` the 8 bit-centres — the exact firmware of `rtl/pe_soc_a3_tb.v` |
| `host_demo.pasm` | drives `uo_out = 0x3C` and parks — the deterministic target for the PC load path |

All four `pec build` to certified images and round-trip through `pec dis`
(`tools/pec/test/`):

```sh
dune test ./tools/pec/test/
```

## Image format

One 32-bit instruction word per line as 8 hex digits (`#` comment lines allowed;
`pec build` writes two provenance comment lines). This is exactly the word
stream the RTL SPI loader consumes (`rtl/pe_soc_a3_tb.v`), MSB-first.

## H2 — load onto the chip from the PC: `host/pec_load.py`

One command from a `pec build` image to a running chip in **simulation**, over
the same pin-level bridge the H1 host driver uses (`pe_host.PinBridge`/`PeHost`):

```sh
# build the Verilated bridge once (if not already built):
source local-flow/env.sh && bash host/run_host.sh      # produces host/obj_dir/pe_bridge

# output-drive demo: load the certified image, run, observe uo_out
dune exec ./tools/pec/pec.exe -- build tools/pec/examples/host_demo.pasm -o /tmp/host_demo.hex
python3 host/pec_load.py /tmp/host_demo.hex --expect-out 0x3C
#   -> pec_load: PASS -- image loaded and ran on the Verilated chip

# RX read-back demo: sample a statically-held input byte, read the RX FIFO back
python3 host/pec_load.py /tmp/sample_demo.hex --uio 0xA5 --rx 3 --ticks 300 \
        --expect-rx 0xA500,0x0500,0xA000
```

`pec_load.py` is DUT-agnostic — it reads the hex image, loads it over SPI, runs,
and (optionally) reads the RX FIFO / observes the output byte, driving the chip
purely through its pins. Swap `PinBridge` for a demo-board back-end and the same
certified image loads onto real silicon.

## Honest scope

- **Certifier.** `pec certify` discharges A2 (the sequencer keeps its runway:
  `e[k] ≤ f[k]`) statically, with the real two-phase-fetch timing model
  (2 clocks/instruction, time base +1 tick/clock) — the logic of
  `test/schedcert/schedcert.ml`, extended to model the A3 input appointments
  (`SAMPLE` advances the time base by its `LOAD`-staged delay; `TSTAMP` arms a
  parallel watcher and carries no sequencer deadline) exactly as `emu.ml` does,
  so input-appointment firmware certifies correctly instead of being spuriously
  rejected. Programs containing a `WAITPIN` are certified **up to** the wait
  (timing past a reactive wait is input-dependent) and reported as such.
- **Branches in the certifier** follow counter loops exactly; `BRPIN` is treated
  as fall-through (static worst case), matching `schedcert.ml`.
- **PC load is verified by behaviour.** The RTL has no program-memory read-back
  port, so `pec_load.py` confirms a load by running the image and checking the
  driven output / RX captures — not by reading the program image back and
  checksumming it (an RTL follow-on, noted in `host/README.md`).
- `pec run` is the cycle-honest **emulator** (`Emu.run`), a quick local check and
  the golden model — not the RTL. The RTL co-simulation lives in `rtl/` + `host/`.
