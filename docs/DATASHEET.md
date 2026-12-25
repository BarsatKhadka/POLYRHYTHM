<div align="center">

# POLYRHYTHM — Datasheet

**A timing-certified programmable I/O architecture for concurrent protocol emulation**

Implementation module `tt_um_barsat_pe_chip_mt_hs_rx_bm` · IHP 130 nm CMOS5L (`sg13`) · Tiny Tapeout 6×4

</div>

---

## 1. Features

- **Programmable protocol engine** — a protocol is firmware, not gates. A 9-verb instruction set turns any serial or timed protocol into a stream of scheduled I/O *events*.
- **Four concurrent execution contexts** — one shared sequencer, four independent program counters, event queues, and I/O pin sets. Protocols transmit *and* receive in parallel.
- **Zero cross-thread output-fire jitter** (formally verified) — independent per-context event dispatch; two outputs due on the same cycle both fire on that cycle.
- **Transmit:** scheduled pin drives (`SET`/`SHIFT`), atomic multi-pin writes (`SETM`), loops and pin-conditional branches.
- **Receive:** timed sampling (`SAMPLE`), edge timestamping (`TSTAMP`), a 16-entry RX FIFO per context, and reactive control (`WAITPIN`/`BRPIN`).
- **On-chip CRC16-USB** coprocessor (`CRC` verb), off the fire path.
- **SRAM-backed wide firmware** — context 0 uses a 256×32 single-port SRAM macro (holds a full USB low-speed packet); contexts 1–3 use 32-word register files.
- **50 MHz**, timing closed at all three PVT corners; DRC/LVS clean; **official Tiny Tapeout precheck passes**.
- **Simple SPI host interface** — load firmware over 3 wires, assert `run`, done.

## 2. General description

POLYRHYTHM is a reprogrammable I/O processor. Instead of a fixed controller per protocol,
it represents every operation as a **timed event** — a tuple *(deadline, pin, value)* — and
separates *computing* events from *firing* them. A small instruction sequencer executes a
loaded program and pushes events into a priority queue ordered by deadline; a free-running
32-bit time counter fires each event the instant its deadline is reached.

Because event computation and event firing are decoupled, a single sequencer serves four
independent contexts without any context stealing another's timing: when two contexts have
events due on the same clock cycle, both fire on that cycle through separate, pin-masked
output paths. Each context additionally has receive hardware (timed sampling, edge
timestamping, a 16-entry RX FIFO), so four protocols can be received concurrently and in
isolation. Disjoint pin-ownership masks guarantee one context can never read or drive
another's pins.

The device is implemented in Hardcaml and Verilog, hardened on the IHP 130 nm CMOS5L
process within a 6×4 Tiny Tapeout tile.

## 3. Block diagram

![POLYRHYTHM architecture](img/polyrhythm_architecture.png)

*Shared instruction issue (left) feeds four contexts; independent event dispatch (center)
fires due events on their owned pins with one shared time reference; per-context receive
(bottom) captures samples and edge timestamps into four RX FIFOs.*

## 4. Pin description

Standard Tiny Tapeout interface: 8 dedicated inputs (`ui`), 8 dedicated outputs (`uo`),
8 bidirectional (`uio`), plus `clk`, `rst_n`, `ena`.

| Pin | Dir | Name | Function |
|---|---|---|---|
| `ui[0]` | In | `host_sck` | SPI loader clock (data sampled on rising edge) |
| `ui[1]` | In | `host_mosi` | SPI loader data in (MSB-first) |
| `ui[2]` | In | `host_cs_n` | SPI loader chip-select, active low |
| `ui[3]` | In | `run` | Mode select: `0` = load, `1` = run |
| `ui[4..7]` | In | — | Unused |
| `uo[0..7]` | Out | `pin0..pin7` | Protocol I/O, pins 0–7 (context-owned outputs) |
| `uio[0..7]` | I/O | `pin8..pin15` | Protocol I/O, pins 8–15 |
| `clk` | In | clock | 50 MHz system clock |
| `rst_n` | In | reset | Active-low synchronous reset |
| `ena` | In | enable | Tile enable (driven high when selected) |

**Pin ownership.** Each context owns a disjoint set of output pins; it can only drive and
only observe its own pins.

| Context | Mask | Pins |
|---|---|---|
| 0 | `0x0003` | pin 0, pin 1 *(e.g. USB D+/D−)* |
| 1 | `0x0004` | pin 2 |
| 2 | `0x0018` | pin 3, pin 4 |
| 3 | `0x00E0` | pin 5, pin 6, pin 7 |

## 5. Functional description

### 5.1 Timed-event model
An output event is *(deadline t, pin p, value v)*. Instructions such as `SET` and `SHIFT`
*generate* events; they do not touch the pins directly. Events enter the context's queue
sorted by deadline. A 32-bit free-running counter is the time reference; when it reaches an
event's deadline the event pops and its value drives the pin. Comparisons are wrap-safe, so
counter rollover is handled; an event whose deadline already passed still fires, and a
sticky `late` flag records the miss.

### 5.2 Instruction sequencer
A shared sequencer round-robins across the four contexts: fetch → decode → issue. Each
context keeps its own program counter and state. For context 0 (SRAM-backed), fetch is
**three-phase** — request from SRAM, latch the returned word in a pipeline register, then
decode/execute — which keeps the SRAM read path out of the decode critical path and lets
the design meet 50 MHz.

### 5.3 Priority queue and dispatch
Each context has a 4-entry event queue (16 events total across the chip). Within a context,
events are generated in nondecreasing deadline order and held head-first. A small head-sort
orders the four queue heads for *next-deadline reporting only* — it does **not** gate
firing. Each context checks its own head against the shared counter and dispatches
independently, which is what provides zero cross-thread firing delay.

### 5.4 Concurrency and isolation
Four contexts, disjoint pin masks (§4). Spatial isolation (one context cannot change
another's outputs) and temporal isolation (an in-time event fires on its deadline cycle
regardless of other contexts) are both machine-checked in Z3 (§12).

### 5.5 Receive path
`SETM` provides `SAMPLE` (read masked pins at a scheduled time) and `TSTAMP` (arm an edge
watch; latch the counter on the selected edge). Captured data lands in a per-context
16-entry RX FIFO, read back with `RXLD`. All 16 input pins pass through two-flop
synchronizers (2-cycle latency). `WAITPIN`/`BRPIN` let a program stall or branch on a live
pin; while one context waits, the sequencer serves the others.

### 5.6 CRC unit
The `CRC` verb drives a CRC16-USB engine off the fire path: `INIT` (seed `0xFFFF`), `FEED`
(fold accumulator bits, LSB-first), `READ` (`accumulator ← crc ⊕ 0xFFFF`). It does not
advance time.

## 6. Memory map

Firmware is loaded through a single linear write counter (`load_addr`); each 32-bit word
written auto-increments it. The address space is partitioned per context:

| Address range | Target | Size |
|---|---|---|
| `0 … 255` | Context 0 program memory (256×32 SRAM macro) | 256 words |
| `256 … 287` | Context 1 program memory (register file) | 32 words |
| `288 … 319` | Context 2 program memory (register file) | 32 words |
| `320 … 351` | Context 3 program memory (register file) | 32 words |

`load_addr[8]` selects the context-0 SRAM region (low) vs. the register-file region (high);
`load_addr[6:5]` picks context 1/2/3 within the high region. **Total: 352 words.** Program
memory has no reset and reads undefined until written, so firmware must be loaded before
`run` is asserted (the device powers up in load mode).

## 7. Instruction set

One 32-bit word per instruction. The single-source ISA definition drives the assembler,
disassembler, and hardware decoder (a drift test enforces agreement).

**Word layout**

| Field | Bits | Width | Use |
|---|---|---|---|
| `op` | `[31:28]` | 4 | Opcode |
| `pin` | `[27:24]` | 4 | Target pin (0–15) |
| `flags` | `[23:16]` | 8 | Per-op modifiers (below) |
| `operand` | `[15:0]` | 16 | Delay / count / branch target / immediate / pin-mask |

**Flag bits** (`flags[7:0]`): `[7]` is-config · `[5:4]` SETM kind (00 OUTPUT, 01 SAMPLE,
10 TSTAMP, 11 RXLD) · `[3]` chain (group simultaneous pin updates) · `[2]` counter select
(c0/c1) · `[1:0]` value/mode (`SET`: 00 Low, 01 High, 10 HiZ) · `[0]` level/edge polarity.

**Opcodes**

| Mnemonic | op | Operands | Function |
|---|---|---|---|
| `LOAD` | `0` | imm[15:0] | Load 16-bit immediate into the accumulator (shift source / constants) |
| `SET` | `1` | pin, value, delay, chain | Drive pin to 0/1/HiZ after an optional delay; `chain` groups a simultaneous update |
| `SHIFT` | `2` | pin, delay, chain | Shift one accumulator bit out onto pin |
| `SETC` | `3` | counter, n | Load loop counter c0/c1 |
| `BRNZ` | `4` | counter, target | Branch while counter ≠ 0, decrementing it |
| `BRPIN` | `5` | pin, level, target | Branch when pin matches level |
| `WAITPIN` | `6` | pin, level | Stall until pin reaches level |
| `SETM` | `7` | mask[15:0], mode, kind | Atomic multi-pin op: drive/release all masked pins in one cycle, or `SAMPLE`/`TSTAMP`/`RXLD` by `kind` |
| `CRC` | `8` | mode | CRC16-USB: `INIT`/`FEED`/`READ` |

**Example encodings:** `LOAD 42` = `0x0000002A` · `SET p3,High` = `0x13010000` ·
`SHIFT p3` = `0x23000000` · `SETC c0,5` = `0x30000005` · `BRNZ c0,→7` = `0x40000007` ·
`WAITPIN p3,1` = `0x63010000` · `SETM mask=0x0003,DRIVE` = `0x70000003` ·
`CRC FEED` = `0x80010000`.

## 8. Operating modes

| Mode | `run` | Behaviour |
|---|---|---|
| **Reset** | — | `rst_n` low: sequencer PC = 0, time counter = 0, queues empty. Device lands in load mode. |
| **Load** | `0` | Firmware is written over the SPI host port (program memory writable only while halted). |
| **Run** | `1` | Sequencer executes from PC = 0; events are scheduled and fired on their deadlines. |

## 9. Host interface (programming)

A minimal SPI-slave loader, active only while `run = 0` and `host_cs_n = 0`:

1. **Reset** — hold `rst_n` low (with `host_cs_n` high).
2. **Load** — with `run = 0`, lower `host_cs_n`, and clock **32-bit words MSB-first** on
   `host_mosi`, sampled on the **rising edge** of `host_sck`. Each completed word writes to
   the next `load_addr` and auto-increments. Raise `host_cs_n` when done.
3. **Run** — set `run = 1`. The sequencer starts at PC = 0 and plays the protocol on the
   output pins.

Any microcontroller or FPGA that can bit-bang these four signals can program the device.

## 10. Electrical and timing characteristics

Signed off across three process/voltage/temperature corners.

| Corner | Voltage | Temp | Setup slack | Hold slack |
|---|---|---|---|---|
| Fast | 1.32 V | −40 °C | +11.32 ns | +0.11 ns |
| Typical | 1.20 V | 25 °C | +8.87 ns | +0.31 ns |
| Slow | 1.08 V | 125 °C | **+3.34 ns** | +0.64 ns |

- **Clock:** 50 MHz (20 ns period), single clock domain, positive-edge. Time resolution = 1 tick = 1 cycle = 20 ns.
- **Setup/Hold TNS:** 0 at all corners. **0 max-slew, 0 max-cap** violations.
- **SRAM read latency:** 1 cycle registered (`A_DOUT` valid one clock after `A_REN`/`A_ADDR`); an additional pipeline register (3-phase fetch) isolates the macro from the decode path.
- **Input synchronization:** two-flop synchronizer on all 16 inputs (2-cycle latency).

*(Numbers are from the signed-off routed netlist of the submitted build.)*

## 11. Physical characteristics

| Parameter | Value |
|---|---|
| Process | IHP 130 nm CMOS5L (`sg13`) |
| Tile allocation | 6 × 4 (Tiny Tapeout) |
| Die area | 1289.28 × 710.64 µm (≈ 916,000 µm²) |
| Cell area | 898,916 µm² |
| Instance utilization | ≈ 78.8 % |
| Top routing layer | Metal4 |
| Hard macros | 1 × `RM_IHPSG13_1P_256x32_c2_bm_bist` (256×32 SRAM) at (40, 40), orientation FS |
| Sign-off | DRC clean, LVS "circuits match", 0 antenna, **TT precheck pass** |

## 12. Verification summary

| Level | Result |
|---|---|
| ISA ↔ model ↔ hardware | Single-source ISA; 16,000 RTL-vs-emulator differential tests pass |
| Encoder ↔ decoder | 69,136 exhaustive inverse tests pass |
| Protocol breadth | 41 implementations, 39 distinct, 6 families (asynchronous, clocked, reactive, pulse-width, pulse-period, parallel), each checked by an independent oracle |
| Hardware | 128/128 RTL + gate-level loopback; 14-family routed-netlist decode campaign (incl. a full USB low-speed packet) |
| Formal | Z3 spatial/temporal isolation + scheduler proofs; RTL SMT property checks; **RTL ≡ routed-netlist sequential equivalence (ABC)** |
| Physical | 50 MHz met all corners; DRC/LVS clean; TT precheck pass |

## 13. Limits and uncharacterized items

- **Not fabricated.** All results are from simulation, formal verification, and the physical
  signoff flow — not measured silicon.
- **Power not characterized.** No power numbers are reported; CMOS5L pads are likewise
  uncharacterized per the shuttle constraints.
- **Throughput.** The shared sequencer bounds issue rate: the four-context build does not
  sustain the worst-case 50 ns 10BASE-T edge interval, and full-speed USB is beyond its
  issue throughput. Reactive (`WAITPIN`) response has a bounded, documented latency; the
  zero-jitter guarantee applies to *scheduled* output events.
- **Queue depth.** Four events per context, statically partitioned (no borrowing).
- **Program memory.** 256 words (context 0) + 32 words each (contexts 1–3).

## 14. Identification

| | |
|---|---|
| Product name | POLYRHYTHM |
| Implementation module | `tt_um_barsat_pe_chip_mt_hs_rx_bm` |
| Process / package | IHP 130 nm CMOS5L, Tiny Tapeout 6×4 |
| Repository | https://github.com/BarsatKhadka/POLYRHYTHM |
| Paper | https://barsat.dev/POLYRHYTHM-paper.pdf |
| DOI | [10.5281/zenodo.25618406](https://doi.org/10.5281/zenodo.25618406) |
| Author | Barsat Khadka |

## 15. Revision history

| Rev | Date | Notes |
|---|---|---|
| 1.0 | Dec 2026 | First datasheet for the signed-off 4-context SRAM-backed build. |
