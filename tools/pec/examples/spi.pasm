# spi.pasm -- SPI master: shift out 8 bits of 0xB4 on MOSI (pin 1) with a
# clock on pin 0 (mode-0-ish: data set, clock high, clock low per bit).
#
# Short 10-tick delays stress the sequencer's runway far harder than UART, yet
# the A2 certificate still passes -- the loop body is 4 instructions (data +
# 2 clock edges + branch) against 30 ticks of delay, so the engine keeps up.
#
#   pec build tools/pec/examples/spi.pasm -o /tmp/spi.hex

LOAD 0xB4          # stage the byte to clock out
SETC c0, 7         # 8 bits total (first + 7 more)

clk:
SHIFT p1, 10       # present the next data bit on MOSI
SET   p0, 1, 10    # clock rising edge
SET   p0, 0, 10    # clock falling edge
BRNZ  c0, clk      # next bit
