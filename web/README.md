# PE-Chip Browser Playground (checklist item D7)

Write a protocol program, run the **OCaml emulator compiled to JavaScript**
(js_of_ocaml), and see its **pin waveform** plus the **firmware schedulability
certificate** — all in the browser, with no server and no network.

The playground reuses the project's single sources of truth unchanged:

- `lib/isa/isa.ml` — the instruction set / assembler builders
- `lib/emu/emu.ml` — `Emu.run` (events / appointments / captures) and `level_at`
- the A2 certifier logic from `test/schedcert/schedcert.ml` (copied into
  `playground.ml`, as other tests copy it, to keep the page self-contained)

## Files

| file            | what it is                                                        |
|-----------------|-------------------------------------------------------------------|
| `playground.ml` | OCaml entry: parses a textual assembly, runs `Emu.run`, certifies A2, and exposes `peChipRun` on the global object via `Js_of_ocaml.Js` |
| `dune`          | builds `playground.ml` to JS with js_of_ocaml and promotes `playground.js` into this directory |
| `playground.js` | the js_of_ocaml build output (defines `window.peChipRun`)         |
| `index.html`    | the page (program editor, examples, verdict banner, waveform)     |
| `app.js`        | front end: calls `peChipRun`, renders the SVG timing diagram + certificate |
| `smoke.js`      | headless Node check (same `peChipRun` the browser uses)           |

## Build

From the repo root, with the project switch on PATH
(`export PATH=/Users/barsat/PE-Chip/_opam/bin:$PATH`):

```sh
dune build web/playground.js
```

This compiles `playground.ml` to JavaScript and writes `web/playground.js` into
this directory (via a promoted dune rule). No existing files are modified.

> One-time tool setup (already done):
> `opam install -y js_of_ocaml js_of_ocaml-ppx`

## Open it

It is fully static — just open the file, or serve the directory:

```sh
# simplest: open the file directly
open web/index.html                 # macOS

# or serve it (any static server works; no backend needed)
python3 -m http.server -d web 8080  # then visit http://localhost:8080/
```

## Headless smoke test

```sh
node web/smoke.js
```

It loads `playground.js`, runs a **UART TX of 0x55** and asserts the emitted
levels are `0101010101` (start bit, `0x55` LSB-first, stop bit) on 434-tick
steps and that A2 certifies **TIMELY**; it also checks that a deliberately
tight loop is flagged **NOT TIMELY**, that a `WAITPIN` program is reported
**reactive**, and that a bad mnemonic returns an error object instead of
throwing. Exit code 0 = pass.

## Assembly syntax

One instruction per line; `#` or `;` starts a comment; blanks are ignored.
Numbers accept decimal or `0x` hex. Branch targets may be written `->N`.

```
load   <imm>                      ; stage shifter / accumulator
set    p<pin> <0|1|Z> [<delay>]   ; drive a pin, advance time by delay
shift  p<pin> [<delay>]           ; emit next shifter bit on a pin
setc   c<0|1> <n>                 ; set loop counter
brnz   c<0|1> <target>            ; dec+branch while counter != 0
brpin  p<pin> <level> <target>    ; branch on input pin level
waitpin p<pin> <level>            ; stall until input pin level (reactive)
setm   <mask> <drive|hiz>         ; atomic multi-pin write (A2)
sample <mask>                     ; timed input capture (A3)
tstamp p<pin> <rising|falling>    ; edge timestamp (A3)
cfg    <reg> <imm>                ; config reg (0=shift dir, 1=frame width)
```

Example — UART TX of `0x55` on pin 0:

```
load 0x55
setc c0 7
set p0 0 434      # start bit
shift p0 434      # 8 data bits, LSB-first
brnz c0 ->3
set p0 1 434      # stop bit
```

## Scope / honesty

- `peChipRun` runs the **real** `Emu.run` and the **real** A2 certifier compiled
  to JS — the waveform and certificate are the emulator's, not a reimplementation.
- The textual assembler here is a thin convenience layer over `Isa` builders; it
  is playground-only and intentionally covers the common verbs. It is not a
  second source of truth for the ISA.
- Headless validation covers `peChipRun` end-to-end under Node (`smoke.js`).
  The DOM rendering in `app.js` (SVG waveform, verdict banner) is exercised by
  opening `index.html`; it is not covered by an automated headless browser here.
