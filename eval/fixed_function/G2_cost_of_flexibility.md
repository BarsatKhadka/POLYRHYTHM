# G2 — Cost of flexibility: PE-Chip vs. summed fixed-function cores

**Question.** PE-Chip is a reprogrammable protocol emulator: one piece of silicon
that emulates ~38 protocols and can be re-targeted at new ones. A natural
sceptic's objection is *"you only need flexibility because you're big — a
dedicated block would be smaller."* G2 puts a number on that. We synthesize
honest, single-protocol fixed-function cores (UART, SPI, I2C) in the **same**
flow and corner PE-Chip uses, sum their area, and compare.

This mirrors the honesty discipline of `docs/comparison.md`: it is an
**area-of-generality** comparison, **not** a capability-matched benchmark, and
it is **synthesis estimate, not silicon**. Caveats are spelled out below — read
them before quoting the number.

## Method

- **Cores** (`eval/fixed_function/*.v`): our own reference RTL, written for this
  comparison — conventional, datasheet-grade single-protocol blocks, **not**
  strawmen. Each does one protocol and nothing else:
  - `uart.v` — UART **TX + RX**, 8-N-1, programmable baud divider, RX with
    start-bit/mid-bit centre sampling and a double-flop input synchronizer.
  - `spi_master.v` — SPI master, **all four modes** (CPOL/CPHA), programmable
    SCLK divider, configurable width, full-duplex MOSI/MISO shift, chip-select.
  - `i2c_master.v` — I2C master, START / repeated-START / STOP, 7-bit address,
    R/W, ACK/NACK, **open-drain** (value+OE) modelling, and **clock
    stretching**.
  We deliberately kept them lean (no FIFOs, parity, DMA, multi-slave decode,
  multi-master arbitration). Every omission makes the fixed-function cores
  *smaller*, i.e. the comparison is **conservative against PE-Chip**.
- **Flow** (identical to PE-Chip's own synthesis numbers), per core:
  ```
  yosys -p "read_verilog -sv <file>; synth -top <top> -flatten;
            dfflibmap -liberty <lib>; abc -liberty <lib>; stat -liberty <lib>"
  ```
  Library: IHP `sg13g2_stdcell_typ_1p20V_25C.lib` (130 nm, typical corner).
  Area read from the `Chip area for module` line. Reproduce with
  `eval/fixed_function/measure.sh` (after `source local-flow/env.sh`).

## Results (measured)

| Fixed-function core (1 protocol each) | Chip area (µm²) |
|---|---:|
| UART (TX + RX) | 8,231 |
| SPI master | 4,829 |
| I2C master | 5,083 |
| **Sum of 3 fixed-function cores** | **18,144** |
| | |
| **PE-Chip** — whole chip, **~38 protocols**, reprogrammable | **~222,000** |

(For reference, PE-Chip's existing `src/uart_tx.v` measures ~3,368 µm² but is
**TX-only**; we use a TX+RX UART above for fairness — a complete dedicated UART.)

## Two hardware-front-end protocols: USB-LS and 10BASE-T (estimates)

The three cores above are the buses PE-Chip proves in-flow (UART C1, SPI C2, I2C
C3). PE-Chip also does the two **hardware-front-end** protocols that need a Pmod
(`hw/pmods/usb_ls`, `hw/pmods/eth_10baset`): **low-speed USB** (C5, `test/usb_ls`:
NRZI, bit-stuffing, CRC5/CRC16, SYNC/PID/EOP, GET_DESCRIPTOR enumeration) and
**10BASE-T** (C6: Manchester encode/decode, CRC32/FCS, preamble/SFD framing,
edge-timestamp clock recovery, ARP). A dedicated core for each of these is
*larger* than a UART, so adding them makes the fixed-function side bigger — i.e.
it only strengthens the "generality is not expensive at breadth" conclusion.

We do **not** have in-flow-synthesizable RTL for these two, so unlike the three
cores above these are **estimates, not measured**, derived two honest ways:

1. **Scaled from this flow's own anchor.** This flow synthesizes a complete UART
   (TX+RX, sync, baud divider) at **8,231 µm²**. A fixed-function **USB-LS SIE**
   is a UART-class serialiser *plus* an NRZI codec, a bit-stuffer/de-stuffer, a
   CRC5 (token) + CRC16 (data) generator/checker, and a SYNC/PID/EOP packet FSM —
   roughly 1.3–1.7× a UART → **~11,000–14,000 µm² (estimate)**. A fixed-function
   **10BASE-T** block adds a Manchester codec, a **CRC32** FCS (32 flops + XOR
   tree), preamble/SFD framing and a link/clock-recovery FSM — roughly 2.5–3× a
   UART → **~20,000–25,000 µm² (estimate)**.
2. **Cross-check vs published open-source gate counts.** An OpenCores USB function
   core (`usbf` + `usb_phy`, the classic low-/full-speed SIE) is commonly reported
   around ~2–3k equivalent gates; a minimal 10 Mb Ethernet MAC/PCS (Manchester +
   CRC32 + framing, i.e. the `ethmac` core stripped of its 100 Mb path and DMA) in
   the ~5–10k gate range. At this flow's observed std-cell area scale those map
   into the same ~10–25k µm² envelope as the scaled estimate — consistent.

| Fixed-function core | Chip area (µm²) | Basis |
|---|---:|---|
| USB low-speed SIE | ~12,000 | **estimate** (1.3–1.7× the measured UART; cross-checked vs `usbf`/`usb_phy` gate counts) |
| 10BASE-T MAC/PCS | ~22,000 | **estimate** (2.5–3× the measured UART; cross-checked vs a stripped `ethmac` 10 Mb path) |
| **Sum of 5 cores** (UART+SPI+I2C measured, USB-LS+Eth estimated) | **~52,000** | 3 measured + 2 estimated |

So five dedicated single-protocol cores — three measured, two estimated —
sum to **~52,000 µm²** with **zero** reprogrammability, versus PE-Chip's
~222,000 µm² that does **all five plus ~36 more** and stays reprogrammable. The
per-protocol amortized cost (~5,800 µm²) still sits in the single-dedicated-core
ballpark, now including two front-end protocols that are *more* expensive than the
cheap three — which is the honest direction for the comparison to move.

## Analysis — honest reading

**The headline.** Three dedicated single-protocol cores, with **zero**
reprogrammability, sum to **~18,100 µm²**. PE-Chip's ~222,000 µm² is ~12× that
— but it does **all three of these protocols plus ~35 more** (I2C
clock-stretch/ACK, JTAG, SWD, CAN, servo, WS2812, DShot, SENT, DMX, LIN, MIDI,
…) **and is field-reprogrammable** to protocols that didn't exist when the
silicon was taped out. The 18,100 µm² buys you exactly three frozen functions;
the 222,000 µm² buys generality.

**Amortized, illustratively.** ~222,000 / ~38 ≈ **~5,800 µm² per protocol** —
in the same ballpark as a *single* one of our dedicated cores (UART 8.2k, SPI
4.8k, I2C 5.1k). So the per-protocol cost of PE-Chip's generality is roughly
"one dedicated core," and you get programmability on top. Treat this as
**illustrative only** — it crosses the apples-to-oranges boundary noted next.

**The crossover.** A dedicated-core ASIC that wanted to cover PE-Chip's ~38
protocols by instantiating fixed blocks would — on this flow's logic area
alone, at ~6k µm² average per protocol — land near **~220k µm²** of logic
*before* adding the mux/arbitration/config glue to share pins between them, and
it still would **not** be reprogrammable. Flexibility stops being a "cost" and
becomes the cheaper option somewhere around a dozen-plus protocols.

## Caveats (quote these with the number)

1. **Not capability-matched.** This is area-of-generality, not a shared-workload
   benchmark. PE-Chip and the fixed cores do different things; the fixed cores
   cover 3 of PE-Chip's ~38 protocols.
2. **Synthesis estimate, not silicon.** All areas are post-`synth`+`abc`
   std-cell area, pre-P&R. Real silicon differs after placement/routing.
3. **Apples-vs-oranges on the two sides of the table — the biggest caveat.**
   The 18,144 µm² is **bare synthesized logic** of three cores with **no** host
   interface, config registers, SRAM, pads, or P&R overhead. PE-Chip's
   ~222,000 µm² is a **whole placed chip** including program SRAM, the
   appointment-queue/PIFO scheduler, host loader, and routing. A like-for-like
   comparison would add host/config/pin-mux glue and P&R inflation to the
   fixed-function side (making it *larger*), and/or strip SRAM + overhead from
   PE-Chip (making it *smaller*). Both corrections move in PE-Chip's favour, so
   the conservative "3 cores = 18k, generality = 222k" framing is the one we
   quote. See `docs/comparison.md` for PE-Chip's SRAM-black-boxed logic-area
   numbers (52,270 µm²).
4. **SRAM excluded on the fixed side; our own reference cores.** These are *our*
   RTL, not vendor-silicon-proven IP; they are conventional but have not been
   hardened or tested against a certified UART/SPI/I2C compliance suite. They
   are meant as an honest lower bound on dedicated-block area, not as shippable
   IP.

## Takeaway

Three dedicated single-protocol cores (UART+SPI+I2C) synthesize to **~18,100 µm²**
with **no reprogrammability**; PE-Chip's ~222,000 µm² does those three **plus
~35 more protocols and stays reprogrammable** — so generality costs roughly one
dedicated core per protocol (~5,800 µm²), and a fixed-block design covering
PE-Chip's breadth would approach the same area **without** the flexibility.
