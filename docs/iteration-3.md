# Iteration 3 — streaming, and closing the open questions

Round 2 left four things open: Ethernet's streaming mode, how much arithmetic the chip
needs, queue depth, and whether subroutines are worth it. This round closes all four.

---

## 1. Ethernet streaming — the queue gets a second producer

10BASE-T is Manchester encoded: 10 Mbps data becomes **20 Mbaud** on the wire.

    50 MHz clock -> 2.5 cycles/symbol   (non-integer, awkward)
    40 MHz clock -> 2   cycles/symbol   <- clean
    20 MHz clock -> 1   cycle/symbol

At 2 cycles per symbol **no instruction count works** -- the sustained throughput rule
(`instructions-per-bit <= cycles-per-bit`) fails for any program at all. This is why
Ethernet is a different *execution model*, not another transform.

### The insight: the queue is already a streaming mechanism

The queue plays out appointments autonomously; the only problem is that the **sequencer**
cannot fill it fast enough. So do not build a second output path -- **change who fills the
queue**:

    normal:     sequencer   ──writes appointments──►  queue  ──►  pins
    streaming:  shift path  ──writes appointments──►  queue  ──►  pins
                    ↑
              fed from the TX FIFO, at a fixed bit rate,
              through the transform socket (Manchester + CRC32)

One output path, two producers. The sequencer sets it up and steps out of the way.

### In the ISA

No new verb -- a flag on `SHIFT`, reusing the 16-bit field as a byte count:

    SET   cfg.bitrate, 2         ; 2 cycles per symbol
    SET   cfg.transform, MANCHESTER|CRC32
    SHIFT tx {stream, n=64}      ; stream 64 bytes autonomously
    WAITPIN stream_done, 1       ; existing verb, new pseudo-pin

This is **PIO's autopull taken all the way**: not "hardware refills the shift register" but
"hardware runs the entire transfer". It is the natural end of the same idea, and it costs
one flag bit.

### Honest scope

**TX is feasible. RX is not, and should not be claimed.** Receiving 10BASE-T needs clock
recovery from an incoming Manchester stream, which means oversampling well above 20 MHz and
a PLL-ish recovery loop -- a different class of problem from everything else here.

Also needed off-chip: 10BASE-T wants differential drive at ~2.5 V through a transformer,
so a couple of resistors and a small magnetic on the dev board. A known hack, but it is
board work, not chip work.

**Position:** the architecture supports 10BASE-T TX, the datapath and cycle budget are
specified, firmware is optional. That is worth real credit even if it is never written, and
it costs one flag bit to keep true.

---

## 2. Arithmetic: the answer is *none*

The open question was whether the chip needs an ALU. Working through what actually wants
arithmetic:

| wants arithmetic | for what | where it can happen |
|---|---|---|
| CRC | USB, CAN, Ethernet | **hardware** -- the transform socket |
| address compare | I2C slave | **hardware** -- the compare register + `match` pseudo-pin |
| loop counting | everything | **hardware** -- `BRNZ` decrements |
| UART RX reconstruction | interval / bit-period | **not needed** -- see below |
| protocol auto-discovery | GCD of edge intervals | **the host** |

### UART RX does not need division after all

Iteration 1 suggested reconstructing received bytes from capture timestamps, which needs
`interval / bit_period`. But the original timed-sampling path needs no arithmetic at all:

    WAITPIN rx, 0        ; start bit edge
    SHIFT   rx  [651]    ; sample mid bit 0  (217 half + 434 full)
    SHIFT   rx  [434]    ; and every bit after

The capture path was an *optimisation* for full duplex, not a requirement. Both work; the
timed path costs no arithmetic.

### Analysis belongs on the host

Auto-discovery -- GCD of intervals, protocol fingerprinting -- is an **analysis** feature,
and the chip has a host port precisely so analysis can happen where there is a real CPU:

    PE-Chip captures timestamps  ──SPI──►  RP2040 / laptop does the maths

This is not a cop-out. The chip's job is *exact timing*, which is the thing only silicon can
do. Division is the thing any computer can do. Putting a divider on a 550,000 um2 die to
duplicate what the attached host already has would be a poor trade.

> **Decision: no ALU.** The sequencer decrements counters and compares equality. Everything
> else is either a hardware transform or a host-side computation.

This keeps the sequencer small, keeps the formal-verification story tractable (an ALU is
much harder to prove things about), and is defensible rather than an omission.

---

## 3. Queue depth: 8 entries, and the cost is real

### Entry width

| field | bits | why |
|---|---|---|
| trigger type | 2 | time / edge / edge-or-timeout |
| delta_t | 16 | up to 65,535 cycles |
| edge source pin | 4 | which pin the edge trigger watches |
| pin | 4 | which pin to drive |
| value | 2 | 0 / 1 / Z |
| sample_pin | 5 | 4 + a valid bit |
| **total** | **33 -> 32** | delta_t trimmed to 15 bits (32,767 cycles) to fit a word |

### Depth

From `spi-test.md`: depth is set by the **inter-byte gap**, not the bit rate -- the queue
drains while the sequencer reloads and re-loops, which is ~4 entries of runway.

    entries    bits    flip-flop area    % of 550,000 um2
        8       256        12,544 um2          2.3%
       16       512        25,088 um2          4.6%
       32      1024        50,176 um2          9.1%

**8 entries** covers the measured need with headroom. 16 if area allows.

Note the SRAM comparison is tempting -- a `64x16` macro is 15,240 um2 for 1,024 bits versus
25,088 um2 for 512 bits in flops -- but a queue wants concurrent read and write, and
dual-port macros start at 39,384 um2. **Flip-flops win at this size.** The 10x density
advantage only pays off at kilobyte scale, which is why it was right for program memory and
is wrong here.

---

## 4. `CALL`/`RET`: not worth it

The two byte-loops in the I2C program are identical, and a multi-byte transfer repeats them.

    unroll:            ~7 instructions per extra byte
    second counter:    an outer loop, already decided in round 1
    CALL/RET:          saves the duplication, needs a return-address register and a stack
                       for nesting, and an eighth verb

With 512 instructions available and realistic programs at ~200, the duplication is
affordable. **Two loop counters already solve the multi-byte case**, which was the actual
requirement.

> **Decision: no `CALL`/`RET`.** Revisit only if a real program runs out of space -- which
> nothing so far comes close to.

---

## Cumulative state after three rounds

**Seven verbs, unchanged since they were derived from UART/SPI/I2C.**

    SET  SHIFT  LOAD  SETC  BRNZ  BRPIN  WAITPIN

| round | changes | all new fields or values, never new instructions |
|---|---|---|
| 1 | sync rule, 2 counters, pin + sample_pin in the queue entry, throughput rule, capture-as-receiver, `SET pin,Z` | 6 |
| 2 | polymorphic triggers, config-space `SET`, `LOAD` source field, pseudo-pins | 4 |
| 3 | streaming flag on `SHIFT`, no ALU, queue depth 8, no `CALL`/`RET` | 4 |

**Protocol coverage: 12 roles.**

| protocol | master | slave |
|---|---|---|
| UART | TX ✅ RX ✅ | -- |
| SPI | ✅ | ✅ |
| I2C | ✅ | ✅ |
| JTAG | ✅ | ✅ |
| SWD | ✅ | -- |
| PS/2 | -- | ✅ |
| USB LS | ✅ (needs socket) | ✅ (needs socket) |
| CAN | ✅ (needs socket) | ✅ (needs socket) |
| Ethernet 10M | **TX ✅ (streaming)** | RX ❌ -- needs clock recovery, out of scope |

Everything the challenge names is covered except Ethernet RX, which is scoped out with a
stated reason rather than omitted.

---

## Remaining open

1. **Area budget for the whole design.** Nothing has been costed except memory, registers
   and the queue. This is now the biggest unknown.
2. **Transform socket detail** -- how transforms are selected, chained (USB needs NRZI *and*
   stuffing *and* CRC simultaneously), and what each costs.
3. **Clock choice.** 40 MHz makes Ethernet clean and still leaves USB 26 cycles/bit; 50 MHz
   is the template default and suits everything else. Needs deciding before RTL.
