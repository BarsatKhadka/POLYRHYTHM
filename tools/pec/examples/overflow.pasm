# overflow.pasm -- a program that A2-CERTIFIES (every appointment is produced long
# before its deadline) yet OVERFLOWS the 16-entry appointment queue: it enqueues
# 20 appointments, each with a large fire-time, far faster than the time base can
# drain them, so > 16 are in flight at once. The plain A2 certifier passes it; the
# EXTENDED certifier (test/certmodel) REJECTS it on queue capacity (B3/A5).
#
# Each SET advances the schedule clock `now` by 1000 ticks, so appointment k fires
# at tick 1000*k, but all 20 are produced within ~40 clocks (2 clk/instr). By the
# time the first real appointment (k=1, fires at 1000) is due, all 20 are queued
# -> peak occupancy 19 in-flight (> 16). The queue cannot hold them.
#
#   pec certify tools/pec/examples/overflow.pasm   # A2 PASS (slack huge)
#   dune exec ./test/certmodel/certmodel.exe       # REJECT: queue capacity

SET p0 1 1000
SET p1 1 1000
SET p2 1 1000
SET p3 1 1000
SET p4 1 1000
SET p5 1 1000
SET p6 1 1000
SET p7 1 1000
SET p8 1 1000
SET p9 1 1000
SET p10 1 1000
SET p11 1 1000
SET p12 1 1000
SET p13 1 1000
SET p14 1 1000
SET p15 1 1000
SET p0 1 1000
SET p1 1 1000
SET p2 1 1000
SET p3 1 1000

spin:
SETC c0 1
BRNZ c0 spin
