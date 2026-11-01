# unschedulable.pasm -- a deliberately NOT-timely program.
#
# A long counter loop with only 1-tick delays: the sequencer cannot keep up
# with the appointments it schedules, so `pec certify` reports A2 VIOLATED /
# REJECT. The first appointment instruction is the `SET p0, 1, 1` below --
# that is the line where the inline diagnostic must land.

LOAD 0xFF
SETC c0, 50
loop:
SET p0, 1, 1
SET p0, 0, 1
SHIFT p1, 1
BRNZ c0, loop
