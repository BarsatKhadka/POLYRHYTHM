# Iteration 4 — the transform socket, and does it all fit?

Two things left that could still sink the design: the transform socket was hand-waved as
"a box in the path", and nothing had been costed except memory. This round does both.

---

## 1. The transform socket is a pipeline, not a mux

The error in the earlier sketch was treating transforms as **alternatives** -- pick parity
*or* CRC *or* NRZI. USB needs **NRZI and bit-stuffing and CRC at the same time**, so they
are a chain.

### TX order

    shift register ──► CRC ──► bit-stuff ──► NRZI/Manchester ──► pin
                        │          │              │
                    compute     insert        encode
                    over RAW    extra bits    the line
                    data                      levels

Order is not arbitrary and getting it wrong is a classic protocol bug:

- **CRC before stuffing.** The CRC is computed over the *unstuffed* data -- stuffed bits are
  a line-level artifact and must not enter the checksum.
- **Stuffing before NRZI.** Stuffing exists to force transitions for clock recovery, and
  NRZI is what turns a bit into a transition. Stuff first, then encode.

### RX order — the exact inverse

    pin ──► NRZI/Manchester decode ──► de-stuff ──► CRC check ──► shift register

### Each stage is independently bypassable

    protocol      CRC        stuff      line encoding
    UART/SPI/I2C  off        off        off
    JTAG/SWD      off        off        off
    PS/2          parity     off        off
    USB LS        CRC5/16    after 6    NRZI
    CAN           CRC15      after 5    off
    Ethernet      CRC32      off        Manchester

One config register with three fields selects the chain. **For the first three protocols
every stage is off and bits pass straight through**, which is why UART/SPI/I2C never had to
think about this.

### Cost

| stage | implementation | flops | area |
|---|---|---|---|
| CRC | one configurable-polynomial shift register (covers CRC5/15/16/32 by loading a polynomial + width) | 32 | ~1,568 + XOR gates |
| bit stuffing | run-length counter + threshold compare + insert control | ~4 | ~200 + gates |
| NRZI / Manchester | 1 flop, XOR against previous bit or half-bit clock | 2 | ~100 |
| parity | shares the CRC register (parity is CRC-1) | 0 | -- |
| **total** | | **~38** | **~3,000 um2** |

**One configurable CRC covers all four polynomials.** That is the finding that makes the
socket cheap: CRC5, CRC15, CRC16 and CRC32 differ only in polynomial and width, both of
which are config. Parity is the degenerate case.

---

## 2. Does it fit?

Anchored on measured numbers: **49.0 um2 per flip-flop** and **3,368 um2 for the 235-cell
UART**, both from real hardens.

| block | contents | area (um2) | % of 550,000 |
|---|---|---|---|
| **program SRAM** | `1P_512x32`, 2 KB -- **measured** | **79,720** | **14.5%** |
| sequencer registers | PC 9 + shifter 32 + counters 16 = 57 flops | 2,793 | 0.5% |
| instruction decoder | combinational, ~100 cells | ~1,500 | 0.3% |
| edge queue | 8 entries x 32 bits = 256 flops | 12,544 | 2.3% |
| capture FIFO | 8 entries x 32 bits = 256 flops | 12,544 | 2.3% |
| time base | 32-bit counter + compare | ~2,000 | 0.4% |
| transform socket | ~38 flops + gates | ~3,000 | 0.5% |
| config registers | ~140 bits | ~6,900 | 1.3% |
| pin unit | 24 x (mux + oe + edge detect) | ~1,500 | 0.3% |
| host port | SPI slave + address counter | ~2,500 | 0.5% |
| **subtotal** | | **~125,000** | **~23%** |
| routing/CTS margin (+40%) | | ~50,000 | 9% |
| **total** | | **~175,000** | **~32%** |

### It fits, with room to spare

    used    ~32%
    free    ~68%   =  ~375,000 um2

Even doubling every estimate lands at ~64%, still inside budget. The measured SRAM is the
single largest item at 14.5%, and it is the one number that is not a guess.

### What the headroom could buy

| option | cost | value |
|---|---|---|
| deeper queue + capture (32 entries each) | +75,000 (14%) | much longer logic-analyser captures |
| **4 KB program SRAM** (`1P_1024x32`) | +60,000 (11%) | 1,024 instructions |
| a second sequencer | ~+25,000 (5%) | genuine parallel protocols |
| dual-port program SRAM | +80,000 (15%) | host loads while running |

**Deeper capture is the best buy.** It directly strengthens the workbench story -- capture
depth is what makes a logic analyser useful -- and it is the feature no competitor has.

---

## 3. Clock choice: 50 MHz

| clock | Ethernet symbol | USB LS bit | SPI 10 MHz | UART 115200 |
|---|---|---|---|---|
| 40 MHz | **2.0 cyc** ✅ | 26 cyc | 4 cyc | 347 |
| **50 MHz** | 2.5 cyc ⚠️ | **33 cyc** | **5 cyc** | 434 |

40 MHz gives clean Manchester timing; 50 MHz gives everything else more room and is the
template default. Since **Ethernet TX is a stretch goal and every other protocol is a
commitment**, 50 MHz is the right default -- and the streaming engine's bit rate is a config
register, so an Ethernet build can simply be clocked at 40 MHz without an RTL change.

> **Decision: 50 MHz default; the design is clock-agnostic because bit rates are config.**

Headroom check: the measured UART closed with **+13.74 ns of a 20 ns period** (~160 MHz
capable) and the SRAM design with **+8.67 ns**. The sequencer is deeper logic than either,
but there is real margin.

---

## 4. State after four rounds

**Seven verbs. Twelve protocol roles. ~32% of the die.**

    SET  SHIFT  LOAD  SETC  BRNZ  BRPIN  WAITPIN

Every change across four rounds has been a new field, value or config register -- **never a
new instruction**. That is the strongest evidence the verb set was derived rather than
guessed.

### Remaining open

1. **Transform enable/bypass control** -- exactly which config bits, and whether the chain
   order is fixed or configurable. Fixed is smaller and covers every protocol in the set.
2. **Capture overflow behaviour** -- stop, or overwrite oldest? A logic analyser usually
   wants "stop on trigger", which implies a trigger condition too.
3. **Whether to spend the headroom** on deeper capture now or keep it as schedule margin.
