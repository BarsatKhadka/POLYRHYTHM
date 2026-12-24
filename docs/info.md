<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

POLYRHYTHM is a **reprogrammable protocol emulator** built on one idea: *timing is data*. Instead of a
fixed UART/SPI/I²C block, the chip computes **events** — tuples `(deadline, pin, value)` — and plays
them out when a free-running counter reaches each deadline. A protocol is therefore *firmware*, not
gates, so the same silicon drives any serial or timed protocol by loading a new program — and it runs
**four of them at once**.

The datapath:

1. **Program memory** — four per-context program memories. Context 0 uses a **256×32 SRAM** macro (big
   enough for a full USB low-speed packet); contexts 1–3 use 32-word register files. Written by the host
   over SPI in *load mode*, fetched by the sequencer in *run mode*.
2. **Shared sequencer** — round-robins fetch/decode/issue across the four contexts, executing a 9-verb
   ISA (`LOAD, SET, SHIFT, SETC, BRNZ, BRPIN, WAITPIN, SETM, CRC`). It computes each event's absolute
   deadline and pushes it into that context's queue. `WAITPIN`/`BRPIN` let a program react to a live
   input (e.g. I²C clock-stretch or ACK/NACK); on resume the schedule time is updated so later events
   stay correctly placed in real time.
3. **Per-context event queues** — four time-ordered queues (4 entries each, 16 total). Each context
   dispatches its own due events, so two protocols due on the same cycle both fire on that cycle —
   **zero cross-thread jitter** (formally verified). Disjoint pin-ownership masks keep contexts isolated.
4. **Time base + pin driver** — a 32-bit free-running counter with wrap-safe comparison; when it reaches
   a queue head's deadline the event pops and drives its pin. A sticky `late` flag records any overdue firing.
5. **Receive + CRC** — each context can `SAMPLE` pins at scheduled times, `TSTAMP` incoming edges, and
   buffer captures in a 16-entry RX FIFO, so four protocols can be received concurrently; an on-chip
   `CRC` verb computes CRC16-USB off the fire path.

Because the emitter (firmware) and the decoder are generated from one single-source ISA, they form a
*provably-inverse pair*: for every message, the decoder exactly inverts the emitter and each message has
a unique waveform (checked exhaustively across protocols). See the full
[datasheet](DATASHEET.md) and [paper](https://barsatkhadka.com/POLYRHYTHM-paper.pdf) for detail.

## How to test

The chip has two modes, selected by `ui[3]` (`run`): **load** (`run=0`) then **run** (`run=1`).

1. **Reset:** hold `rst_n` low for a few clocks, with `ui[2]` (`host_cs_n`) high.
2. **Load firmware:** with `run=0`, pull `host_cs_n` (`ui[2]`) low and clock 32-bit instruction words
   MSB-first into `host_mosi` (`ui[1]`) on the rising edge of `host_sck` (`ui[0]`). Each 32-bit word is
   written to the next program-memory address automatically. Raise `host_cs_n` when done.
3. **Run:** set `run` (`ui[3]`) high. The sequencer executes the loaded program and drives the protocol
   waveform on the output pins (`uo[0..7]` and `uio[0..7]`, the latter configured as outputs).

A worked example is the built-in UART-`0x55` program: load it, assert `run`, and observe `uo[0]`
transmit the byte `0x55` at the programmed bit period. The cocotb testbench in `test/` does exactly this
— it loads the program over the SPI port, runs, and an independent UART receiver decodes `0x55`:

```
cd test && make        # RTL sim
make GATES=yes         # gate-level sim (after the GDS is built)
```

## External hardware

None required. The host interface is a simple 3-wire SPI-style loader driven on the dedicated input pins
(`ui[0]=host_sck`, `ui[1]=host_mosi`, `ui[2]=host_cs_n`, `ui[3]=run`); any microcontroller or FPGA that
can bit-bang these signals can load firmware. The emulated protocol appears on the output pins
(`uo[0..7]`, `uio[0..7]`) and can be wired to the target device or a logic analyzer.
