# Host port

Without this the chip is a brick: it comes back from the foundry with empty SRAM and no way
to be told anything. PIO never needed one -- it has an ARM core on the same die. PE-Chip is
standalone, so this comes out of the pin budget.

---

## What it actually has to do

Four jobs, and only the first is obvious:

| job | when | why |
|---|---|---|
| **load a program** into SRAM | halted | the chip has no other way to learn anything |
| **push data** to transmit | while running | `LOAD` needs a byte to send |
| **pop captured edges** | while running | **without this the logic-analyser feature does not exist** |
| **control** -- run / halt / reset | any time | start and stop the sequencer |

The third one matters more than it looks. Capture, auto-discovery and capture-replay are the
headline novelty, and every one of them needs the timestamps to reach the outside world.
The host port is not a bootstrap convenience; it is the data path for the workbench.

---

## Protocol: SPI slave

    host SCK    ──┐
    host MOSI   ──┼── 3 input pins   (ui_in)
    host CS     ──┘
    host MISO   ───── 1 output pin   (uo_out)

**4 pins.** Chosen because:

- simple to implement -- a shift register and a small state machine, both already designed
- the clock comes from the host, so **no baud agreement and no timing tolerance problem**
- full duplex: a command goes out while the response comes back on the same transaction
- the Tiny Tapeout demo board has an **RP2040 on it**, which speaks SPI natively. That is
  the real host: laptop -> USB -> RP2040 -> SPI -> PE-Chip.

Deliberately on the dedicated banks, not `uio`: the host port never needs tri-state, and the
`uio` pins are the scarce resource.

---

## Address map

The host sees a tiny memory-mapped space:

| address | target | access |
|---|---|---|
| `0x000-0x1FF` | program SRAM, 512 words | R/W, **halted only** |
| `0x200` | control -- run / halt / reset | R/W |
| `0x201` | status -- running, queue depth, FIFO levels | R |
| `0x202` | TX data FIFO (the source for `LOAD`) | W |
| `0x203` | capture FIFO | R |
| `0x204+` | config -- pin modes, shift direction, transform select | R/W |

### Transaction format

    [ cmd ][ addr_hi ][ addr_lo ][ data ... ]

    cmd:  0x01 write, auto-incrementing
          0x02 read,  auto-incrementing

Auto-increment means a 512-word program loads in one long transaction rather than 512
separate ones.

---

## The contention rule

Single-port SRAM does one thing per cycle. If the host writes to it while the sequencer
fetches from it, they collide.

> **Program SRAM is writable only while halted.**

This is not a limitation in practice -- you are not editing a program mid-transfer -- and it
avoids either dual-port SRAM (~2x the area) or cycle-stealing logic. Everything that *does*
need to work while running goes through FIFOs, which are separate from the program memory
and designed for two clients.

---

## Boot sequence

    1. reset            -> sequencer halted, SRAM undefined
    2. host writes program to 0x000...
    3. host writes config (pin modes, shift direction)
    4. host writes 0x200 = RUN
    5. sequencer starts at PC = 0
    6. while running: host pushes TX data, pops captured edges
    7. host writes 0x200 = HALT to stop

Step 1 matters: **reset must land in the halted state**, or the sequencer starts executing
undefined SRAM contents at power-up.

---

## Cost

| | |
|---|---|
| pins | 4 (3 in, 1 out) -- leaves ~5 in and ~7 out spare, all 8 `uio` free |
| area | shift register + state machine + address counter, roughly 1,500-3,000 um2 = **~0.5%** |

Comparable to the UART transmitter already built (3,368 um2), which is a reasonable sanity
check since it is much the same machinery.

---

## Open questions

1. **Is 4 pins right?** A 2-pin variant (UART-style, no clock) frees two pins but needs a
   baud agreement and is slower to load 2 KB. SPI is the better trade unless pins get tight.
2. **Should the capture FIFO be readable at full speed?** For a logic-analyser session the
   readback rate limits how long a capture can run before the FIFO overflows.
3. **Debug access while running** -- read PC, read registers, single-step? Cheap to add
   through the same address map, and it would make bring-up on real silicon much easier.
   Worth costing.
4. **Does config belong here or in the ISA?** Currently the host writes config registers.
   An alternative is a `CONFIG` instruction so a program can reconfigure itself mid-run --
   which the protocol-switching use case might want.
