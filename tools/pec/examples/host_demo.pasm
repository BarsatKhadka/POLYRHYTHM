# host_demo.pasm -- a deterministic output-drive program for the PC load path
# (host/pec_load.py). Drives the protocol output byte uo_out to 0x3C (pins
# 2,3,4,5 high) with short 4-tick delays, then parks the pc in a spin so the
# value holds while the host observes it. This is the `pec build` -> image ->
# load-into-Verilated-chip end-to-end demonstration (H2); expected uo_out = 0x3C.
#
#   pec build tools/pec/examples/host_demo.pasm -o /tmp/host_demo.hex
#   python3 host/pec_load.py /tmp/host_demo.hex --expect-out 0x3C

SET p2, 1, 4
SET p3, 1, 4
SET p4, 1, 4
SET p5, 1, 4

spin:
SETC c0, 1
BRNZ c0, spin
