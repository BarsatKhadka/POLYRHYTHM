# Architecture brief — PE-Chip

Self-contained context for designing the instruction set and microarchitecture.
**Every number here is measured on the real flow, not estimated.**

---

## 1. The goal

Design an open-source **general-purpose protocol emulator ASIC**: a tiny CPU whose
instruction set is built for reading pins, writing pins, counting cycles and hitting timing
precisely enough to implement real protocols **in firmware rather than fixed logic**.

Explicitly *not* wanted: a UART block + an SPI block + an I2C block on one die. The chip
must support **new protocols after fabrication**. Reference designs to beat: **RP2040 PIO**
and **TI Sitara PRU**.

Judged on novelty of architecture **and** novelty of verification methodology.

---

## 2. Hard constraints (all verified)

### Process and area
- IHP 130nm CMOS5L via Tiny Tapeout, **6x4 tiles = 1289.28 x 710.64 um = 916,214 um2**
- Placement targets 60% density -> **~550,000 um2 of usable standard-cell area**
- **6x4 is the current maximum.** The rules previously said 8x4; they now say 6x4 with 8x4
  (~30% more) under consideration. Design for 6x4; treat 8x4 as upside.
- Top routing layer is **Metal4** (TopMetal1/2 belong to TT's chip-level power grid)

### Clock
- Single clock, template default **50 MHz (20 ns period)**; board can supply up to ~64 MHz
- **Max frequency is the timing resolution** — one cycle is the finest expressible time step

### Pins — 24 total, and this is the sharpest constraint
    ui_in  [7:0]   input only
    uo_out [7:0]   output only
    uio    [7:0]   bidirectional: uio_in / uio_out / uio_oe (per-bit direction)
- **Only the 8 `uio` pins can tri-state**, so they are the entire protocol port.
  Open-drain = hold `uio_out`=0 and toggle `uio_oe`.
- `rst_n` is active low. `ena` can be ignored.
- **There is no CPU beside this chip** (see §6) — the host interface must also fit in these
  24 pins.

---

## 3. Measured costs

| thing | cost | notes |
|---|---|---|
| flip-flop | **49.0 um2/bit** | measured: 24 flops = 1175.7 um2 |
| SRAM `1P_512x32` (2 KB) | **79,720 um2 = 14.5% of usable** | ~4.9 um2/bit, **~10x denser** |
| complete UART TX | **3,368 um2, 235 cells, 24 flops** | ~0.6% of usable |

**SRAM works.** 2 KB placed, routed, LVS-clean and DRC-clean (proven at 8x4; 6x4 uses the same recipe) (see
`docs/sram-solution.md`). Larger macros exist (`1P_1024x32` = 4 KB, 25.5%; `2P_*` dual-port at
~2x area if two programs must fetch on the same cycle).

**Timing headroom:** the UART closed with **+13.74 ns of a 20 ns period** (~160 MHz
capable); the SRAM design with **+8.67 ns**. Shallow logic is cheap; the ISA's decoder and
datapath will spend this.

**Key implication: protocols are cheap, programmability is what costs.** A whole
fixed-function UART is 0.6% of the budget — ~160 would fit. So the die budget should go to the
programmable machinery and the memory, not to protocol-specific hardware.

---

## 4. What the protocols actually demand

### Cycles per bit at 50 MHz — this table decides the architecture

| protocol | bit rate | **cycles/bit** | comfort |
|---|---|---|---|
| I2C standard | 100 kHz | 500 | luxurious |
| UART | 115200 | 434 | luxurious |
| I2C fast | 400 kHz | 125 | fine |
| SPI | 1 MHz | 50 | fine |
| SPI fast | 10 MHz | 5 | tight |
| **USB low-speed** | 1.5 Mbps | **33** | **hard** |
| Ethernet 10M | 10 Mbps | 5 | out of scope |

**Design rule:** put something in hardware only when the cycle budget forces you to.
UART/I2C have hundreds of cycles per bit and are not the driver. USB at 33 cycles/bit is:
in those 33 cycles you must drive the pin, shift, apply NRZI, track bit-stuffing **and**
update a CRC. As separate instructions that is impossible; as side effects of one shift
instruction it is easy.

### Capability ladder — each rung adds one thing

     1. pin drive + precise timing + shift      -> UART, SPI, JTAG, PS/2
     2. + tri-state / open-drain (uio_oe)       -> I2C, SWD
     3. + branch on a pin's value               -> I2C ACK, SWD, CAN arbitration
     4. + parity                                -> PS/2, SWD
     5. + bit stuffing + NRZI                   -> USB, CAN
     6. + CRC (5 / 15 / 16 / 32)                -> USB, CAN, Ethernet
     7. + autonomous streaming (no fetch/bit)   -> Ethernet

Target: rungs 1-6. Must-have now: **UART, SPI, I2C**.

### The three starting protocols, precisely

**UART** — 2 wires, no clock line, asynchronous. Idle high; start bit low (the only sync
point); 8 data bits **LSB first**; stop bit high. Receiver samples mid-bit. ~±2% tolerance.
Needs: hold a pin N cycles, shift LSB-first, count 8, 4-state frame machine.

**SPI** — 4 wires (SCK/MOSI/MISO/CS), master supplies the clock so **no timing tolerance
problem at all**. **MSB first**. Full duplex: shift out and in on the same clock. Four modes
from CPOL (clock idle level) and CPHA (sample on first or second edge) — both must be
configurable. Needs: generate a clock alongside data, shift MSB-first, read a pin while
writing.

**I2C** — 2 wires (SDA/SCL), **open-drain with external pull-ups**, so a device may only
pull low or release. Framing uses otherwise-illegal transitions: **START = SDA falls while
SCL high; STOP = SDA rises while SCL high**; data may only change while SCL is low.
After 8 bits the transmitter **releases SDA and the receiver pulls it low for one clock**
(ACK) — so the chip must turn a pin around mid-byte, read it, and **branch** on the result.
**Clock stretching**: a slow slave holds SCL low, so even as master you must release SCL and
*verify it actually went high* before continuing.
I2C is the one that stresses everything — design for it and UART/SPI come nearly free.

---

## 5. RP2040 PIO — what to beat

### Shape
- 2 PIO blocks, 4 state machines each
- **32 instructions per block, shared by all 4 SMs**
- Per SM: OSR + ISR (32-bit shift registers), X + Y (32-bit scratch), PC, 4x32 FIFO each
  way, fractional clock divider (16 int + 8 frac)
- **Nine instructions**: `JMP WAIT IN OUT PUSH PULL MOV IRQ SET`
- 16-bit encoding: 3 bits opcode, **5 bits delay/side-set in EVERY instruction**, 8 operands
- One instruction per cycle, always, unless explicitly stalled
- Datasheet note: one SM "occupies approximately the same silicon area as a standard serial
  interface block, such as an SPI or I2C controller" — the datapath is cheap, memory is not

### Worth stealing (solved problems)
- **A delay field in every instruction** — a third of the word spent on *when*, not *what*
- **Side-set**: any instruction can also drive pins, free, and it still applies while
  stalled. This is what makes a UART start bit cost zero instructions.
- **Shift counters with autopull/autopush** — hardware refills/empties the shift register at
  a threshold, so no instructions go on FIFO management
- **Fractional clock divider** — set one SM cycle = one bit period and the program does no
  counting at all
- **Pin *direction* as a first-class operation** (`OUT PINDIRS`) — how PIO does open-drain
- **`jmp x--`** — test and decrement in one instruction

Benchmark: **UART TX in 4 instructions**, clock divider at 8x baud. Those four features
collapsed a 9-step recipe into 4 instructions.

### The walls
| wall | consequence |
|---|---|
| 32 instructions shared by 4 SMs | programs must be tiny |
| **no ALU** | cannot compute a CRC — the datasheet's own "Addition" example takes **~1 minute** for one 32-bit add at 125 MHz |
| 2 scratch registers | almost no working state |
| delay capped at 31 cycles | longer waits need a loop, burning X or Y |
| SMs cannot share data, only 8 IRQ flags | no data path between state machines |
| no encoding hardware | NRZI, bit stuffing, CRC all bit-banged |
| timing hand-counted | the programmer writes `[5]` and hopes |

Only 8 fixed branch conditions exist: `always, !X, X--, !Y, Y--, X!=Y, PIN, !OSRE`.
`OUT EXEC` (instructions smuggled through the data FIFO, used by their I2C example for
START/STOP) is a workaround for having no room for real control flow.

---

## 6. The asymmetry that shapes everything

PIO-USB and PIO-CAN exist despite PIO having no ALU — because **PIO is not alone on the
die**. It sits beside two ARM Cortex-M0+ cores and a DMA controller:

    PIO  ->  bit timing, pin wiggling      (needs precision)
    ARM  ->  CRC, framing, protocol logic  (needs computation)
    DMA  ->  moving data between them

**PE-Chip has no CPU beside it.** Nothing to hand a CRC to, nobody to fill the FIFOs, and
programs must be loaded in over its own pins.

So the encoding layer (NRZI / bit-stuffing / CRC) is not a nice-to-have differentiator —
**it is the thing that replaces the ARM core**, and the reason a standalone design can work
at all. Same pattern for capture: PIO's logic-analyser example needs "PIO + DMA + system
RAM"; ours must be self-contained.

**Shape of the advantage:** not "smaller and cleverer than PIO" (they have had years to
polish that) but **self-sufficient** — 2 KB of SRAM instead of 32 instructions, hardware
encoding instead of a CPU next door, timestamps instead of hand-counted cycles.

---

## 7. Novelty candidates already identified

1. **Timestamped edge queue** — the core writes `(delta_t, pin_state)` pairs and hardware
   plays them out against a free-running time base. Removes timing from the instruction
   budget entirely, which is what makes 33 cycles/bit as easy as 434.
2. **Timestamped capture FIFO** — a built-in logic analyser.
3. **Capture -> edit -> replay** — (1) pointed at (2). Sniff an unknown bus, get exact edge
   timings, modify, replay bit-for-bit. Turns the chip from a protocol *emulator* into a
   protocol *workbench*. Costs no extra hardware; it is two planned blocks connected.
4. **Encoding layer on the shift path** — NRZI, bit-stuffing, Manchester, CRC5/15/16/32 as
   *side effects of shifting* rather than separate instructions.
5. **Protocol auto-discovery** — bit period = GCD of edge intervals; UART/SPI/I2C
   distinguished by fingerprint (I2C's open-drain RC rise is slow while its fall is fast —
   a signature no push-pull protocol has). No ML needed.
6. **CAN arbitration** — read-while-write with mid-bit abort. Neither PIO nor most bit-bang
   designs handle it cleanly.

Rejected: ML on-chip (area, determinism, and it would undermine the formal-verification
story). Learning belongs off-chip in coverage-directed test generation.

---

## 8. Open design questions

1. **Instruction width and encoding.** Fixed is simpler to decode and to formally verify;
   variable packs more into SRAM. SRAM is natively 32 bits wide — one 32-bit instruction per
   word, or two 16-bit?
2. **How many scratch registers?** PIO's 2 is painful; each 32-bit register is 32 flops at
   49 um2/bit = ~1,568 um2.
3. **One state machine or several?** A UART needs TX and RX running independently. Dual-port
   SRAM costs ~2x. PIO's answer was 4 SMs sharing one memory, with no data path between
   them — is that the right trade?
4. **Does the edge queue replace the per-instruction delay field, or coexist?** Possibly
   both: delay for control flow, queue for waveform output.
5. **Program loading.** No host CPU, so a loader over the dedicated pins (SPI slave?) —
   costs pins and area.
6. **Streaming mode** (ladder rung 7): does it share the datapath with instruction
   execution, or is it a separate path?
7. **ALU or not?** CRC in hardware may remove the need for general arithmetic entirely —
   or an ALU may be cheaper and more general than four CRC polynomials.

---

## 9. What a good answer looks like

- A concrete **instruction set** (~8-16 instructions) with a bit-level encoding, justified
  against §4's capability ladder — every instruction should be traceable to a protocol that
  needs it.
- A **block diagram** and rough area budget against the ~550,000 um2 usable, using the
  measured costs in §3.
- **UART TX, SPI and I2C written as programs** in that ISA, with cycle counts — I2C
  especially, since it needs turnaround, ACK-branch and clock-stretch handling.
- An argument for **what each hardware feature deletes** from the instruction budget
  (the PIO lens: side-set exists because clocking otherwise costs an instruction).
- Where it **beats PIO**, tied to the walls in §5.
- What it **cannot** do, and why that is the right trade.
