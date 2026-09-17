# Verbs

The ISA, derived from the protocols rather than invented. Each verb has to be traceable
to a protocol step that needs it. **A verb with no protocol behind it does not belong here.**

Method: write the protocol as numbered plain-English steps -> ask what the smallest thing
that does each step is -> collect the verbs -> write the program -> look at what repeats ->
each repetition becomes a hardware feature, and note *what it deletes*.

Status: UART TX done. SPI next, then I2C.

---

## The verb list so far

| verb | operands | what it does | first needed by |
|---|---|---|---|
| `SET` | pin, value, [delay] | drive a pin to a constant | UART idle / start / stop bit |
| `SHIFT` | pin, [delay] | take the next bit out of the shift register onto a pin | UART data bits |
| `LOAD` | ? | get a byte into the shift register | UART — **source is an open question** |
| `SETC` | n | load the loop counter | UART "8 bits" |
| `BRNZ` | target, [delay] | decrement the counter, branch if it is not zero | UART bit loop |
| `WAIT` | n | hold for n cycles | UART bit period — **may be redundant, see below** |

**Hardware features earned so far**

| feature | what it deletes |
|---|---|
| a `[delay]` field on every instruction | a `WAIT` after almost every instruction (10 of 20) |
| counter + decrement-and-branch in one instruction | 7 duplicated `SHIFT` lines, and a separate decrement |

---

## UART TX

### Steps

    1.  hold TX high                 (idle)
    2.  drive TX low                 (start bit)
    3.  wait one bit period
    4.  put data bit 0 on TX
    5.  wait one bit period
    6.  put data bit 1 on TX
        ... 8 data bits, LSB first ...
    20. drive TX high                (stop bit)
    21. wait one bit period

One bit period = 434 cycles at 50 MHz / 115200 baud.

### v1 — literal, 20 instructions

            LOAD  data
            SET   tx, 1          ; idle high
            SET   tx, 0          ; start bit
            WAIT  433
            SHIFT tx             ; bit 0
            WAIT  433
            SHIFT tx             ; bit 1
            WAIT  433
            ... 8 times ...
            SET   tx, 1          ; stop bit
            WAIT  433

### v2 — delay field on every instruction, 11 instructions

`WAIT` followed almost every instruction, so fold it into the instruction word.

            LOAD  data
            SET   tx, 0  [433]   ; start bit, then hold
            SHIFT tx     [433]   ; bit 0
            SHIFT tx     [433]   ; bit 1
            ... 8 times ...
            SET   tx, 1  [433]   ; stop bit

**20 -> 11.** This is PIO's delay field, re-derived. PIO spends 5 bits of every 16-bit
instruction on it, which tells you how load-bearing it is.

### v3 — loop the data bits, 6 instructions

            LOAD  data
            SETC  7                ; 8 bits to go
            SET   tx, 0  [433]     ; start bit
    loop:   SHIFT tx
            BRNZ  loop   [432]     ; decrement, branch, then hold
            SET   tx, 1  [433]     ; stop bit

**11 -> 6.**

Note the cycle accounting: `SHIFT` costs 1 and `BRNZ` costs 1, so the delay is **432**, not
433 — `1 + 1 + 432 = 434`. The delay belongs on the **last instruction of the loop body**,
and the instructions themselves have to be counted.

This hand-counting is exactly the pain a **timestamped edge queue** would remove: express
timing as data (`(delta_t, pin_state)`) instead of as a property of the instruction stream.
At 434 cycles/bit it is merely annoying; at USB's 33 cycles/bit it is fatal.

### What UART TX cannot tell us

It never reads a pin and never makes a decision. So it says nothing about:
input, tri-state, branching on external state, or clock generation.

---

## SPI

*(next — adds: generate a clock alongside data, read a pin while writing, MSB first,
configurable clock polarity and sample edge)*

---

## I2C

*(after SPI — adds: tri-state / open-drain, turn a pin around mid-byte, read it, branch on
what was read, and verify a released clock actually went high)*

---

## Open questions raised so far

1. **Where does `LOAD` get its byte from?** A FIFO fed over the host pins? Directly from
   `ui_in`? This decides whether a FIFO is needed and how the host interface works.
2. **Is `WAIT` still needed** once every instruction has a delay field? Only if a wait
   longer than the delay field can encode is required — 434 needs 9 bits, so the field is
   not small. PIO's is 5 bits (max 31) and it leans on a clock divider instead.
3. **Delay field width.** 9 bits covers 434 directly; a clock divider would let the field
   be much smaller. Which is cheaper?
4. **One counter or several?** UART needs one. Nested loops would need two.
