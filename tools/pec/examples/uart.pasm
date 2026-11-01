# uart.pasm -- UART TX of one byte (0x55) on pin 0, LSB-first.
#
# ~434 ticks/bit = 115200 baud at the documented 50 MHz time base. The whole
# frame is an appointment program: start bit, 8 data bits, stop bit. Timing is
# data (the delays), so the instruction count never perturbs the waveform.
#
#   pec build tools/pec/examples/uart.pasm -o /tmp/uart.hex

LOAD 0x55          # stage the data byte into the shift register
SETC c0, 7         # 7 more data bits after the first

SET  p0, 0, 434    # start bit: drive line low for one bit time

bit:
SHIFT p0, 434      # emit next data bit (LSB-first), hold for one bit time
BRNZ  c0, bit      # loop over the remaining data bits

SET  p0, 1, 434    # stop bit: line high
