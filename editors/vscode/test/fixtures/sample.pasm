# sample.pasm -- exercises every mnemonic + operand kind for the tokenizer test.

LOAD 0x55           # hex immediate
SETC c0, 7          # counter register + decimal

start:
SET  p0, 0, 434     # pin / value / delay
SET  cfg1 3         # config-register write
SHIFT p1, 10 chain  # chain modifier

loop:
BRNZ  c0, loop      # branch on counter
BRPIN p6, 1, start  # branch on pin level
WAITPIN p6, 0       # block until pin level
SETM 0x3C DRIVE     # output mask, drive mode
SAMPLE 0x40         # input appointment
TSTAMP p6, falling  # edge timestamp
