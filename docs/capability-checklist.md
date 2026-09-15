# Capability checklist

The acceptance test for the ISA. Every row is something a protocol demands; the
architecture is finished when every row a target protocol needs has an answer.

Fill it in as evidence arrives. **Do not design from imagination — a row only gets
marked confirmed once a protocol actually needed it.**

**Status key**
- `BUILT` — proven by building it in fixed logic; we know it is real
- `SPEC` — the specification says so; not yet felt first-hand
- `TODO` — not yet investigated

---

## Capabilities

| # | capability | demanded by | status | how the ISA provides it |
|---|---|---|---|---|
| C1 | hold a pin at a fixed value for N cycles | all | BUILT (UART) | ? |
| C2 | shift a register one bit, **LSB first** | UART, I2C | BUILT (UART) | ? |
| C3 | shift a register one bit, **MSB first** | SPI, JTAG | SPEC | ? |
| C4 | count down N and branch when zero | all (bit loops) | BUILT (UART) | ? |
| C5 | remember which phase of a frame we are in | all | BUILT (UART) | ? |
| C6 | divide the clock to an exact bit rate | all | BUILT (UART) | ? |
| C7 | drive a second pin (clock) alongside data | SPI, JTAG, PS/2 | TODO | ? |
| C8 | configurable clock polarity / sample edge | SPI modes 0-3 | SPEC | ? |
| C9 | read a pin into a register | SPI, I2C, all RX | TODO | ? |
| C10 | read and write in the same bit period (full duplex) | SPI | SPEC | ? |
| C11 | release a pin to high-Z (`uio_oe`) | I2C, SWD | TODO | ? |
| C12 | turn a pin around mid-byte and read it | I2C ACK, SWD | TODO | ? |
| C13 | branch on the value read from a pin | I2C ACK, CAN | TODO | ? |
| C14 | wait for an edge / level on a pin | UART RX, I2C stretch, PS/2 | TODO | ? |
| C15 | detect an edge while *also* transmitting | CAN arbitration | SPEC | ? |
| C16 | compute parity over a byte | PS/2, SWD | SPEC | ? |
| C17 | insert a stuffed bit after N identical bits | USB, CAN | SPEC | ? |
| C18 | NRZI encode / decode | USB | SPEC | ? |
| C19 | Manchester encode / decode | Ethernet, some RFID | SPEC | ? |
| C20 | CRC5 / CRC15 / CRC16 / CRC32 | USB, CAN, Ethernet | SPEC | ? |
| C21 | stream a whole transfer with no instruction fetch | Ethernet (5 cyc/bit) | SPEC | ? |
| C22 | timestamp an input edge | capture / auto-discovery | TODO | ? |
| C23 | emit an edge at an absolute timestamp | edge queue | TODO | ? |

Rows are added as protocols are studied. Rows are *not* removed — if nothing needs
a capability, that is itself the finding, and it means one less thing on the die.

---

## Protocol coverage

| protocol | needs | can the ISA express it? |
|---|---|---|
| UART TX | C1 C2 C4 C5 C6 | — |
| UART RX | C1 C4 C6 C9 C14 | — |
| SPI | C1 C3 C6 C7 C8 C9 C10 | — |
| I2C | C1 C2 C6 C9 C11 C12 C13 C14 | — |
| JTAG | C1 C3 C6 C7 C9 | — |
| SWD | C1 C6 C9 C11 C12 C16 | — |
| PS/2 | C1 C4 C9 C14 C16 | — |
| CAN | C1 C6 C9 C13 C15 C17 C20 | — |
| USB low-speed | C1 C6 C9 C17 C18 C20 | — |
| Ethernet 10M | C1 C19 C20 C21 | — |

Target for a solo build: everything except Ethernet. JTAG is the Phase 8 demo
(add a protocol in firmware with the architecture frozen).

---

## Evidence log

Record what each build actually taught, especially surprises.

### UART TX — BUILT, hardened clean (commit 8befcd8)

- Four parts: baud counter, shift register, bit counter, 4-state machine.
- Cost: 3,368 um2, 235 cells, 24 flip-flops. ~0.5% of the 8x4 budget.
- Timing: +13.74 ns slack of 20 ns, so shallow logic; closes near ~160 MHz.
- **Mapping to chip blocks, already visible from one protocol:**

  | UART part | becomes |
  |---|---|
  | baud counter | the delay / timing unit |
  | shift register | the OSR |
  | bit counter | a loop counter (PIO's X) |
  | state machine | the program + program counter |

- Surprise worth keeping: for 0xF0 the wire is *constant* for five periods at a
  time. Nothing in the signal marks the boundaries — the state machine's whole job
  is bookkeeping that is invisible on the wire. Any architecture must make that
  bookkeeping cheap, because it is most of what a protocol program does.

### SPI — next

Watch for: how much does generating a clock cost? (PIO added **side-set** for
exactly this.) Does full duplex want one shift register or two?

### I2C — after SPI

The informative one. Watch for: how awkward is the turnaround? Does branching on
the ACK bit need a general branch, or is a dedicated "skip if pin" enough?
