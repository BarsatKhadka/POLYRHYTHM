# recognizer.pasm -- UART-RX recogniser using A3 input appointments on pin 6
# (RX line, mask 0x40). This is the firmware the SoC testbench runs
# (rtl/pe_soc_a3_tb.v): timestamp the start edge, then SAMPLE the 8 bit centres.
#
#   TSTAMP p6 falling  -> rx[0] = start-edge time
#   LOAD 110; SAMPLE   -> rx[1] = bit 0  (fires 110 ticks in: start edge + 1.5 bits)
#   (LOAD 40; SAMPLE)x7-> rx[2..8] = bits 1..7, one bit period (40 ticks) apart
#
# The captured bits reassemble the received byte; the timestamp dates the frame.
#
#   pec build tools/pec/examples/recognizer.pasm -o /tmp/recognizer.hex

TSTAMP p6, falling   # arm: latch the time base on the start (high->low) edge

LOAD 110             # delay from start edge to the centre of bit 0
SAMPLE 0x40          # bit 0

LOAD 40
SAMPLE 0x40          # bit 1
LOAD 40
SAMPLE 0x40          # bit 2
LOAD 40
SAMPLE 0x40          # bit 3
LOAD 40
SAMPLE 0x40          # bit 4
LOAD 40
SAMPLE 0x40          # bit 5
LOAD 40
SAMPLE 0x40          # bit 6
LOAD 40
SAMPLE 0x40          # bit 7

spin:                # park the pc so it never runs off into uninitialised memory
SETC c0, 1
BRNZ c0, spin
