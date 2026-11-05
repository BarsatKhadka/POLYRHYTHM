import sys
# 1 tick = 20 ns. Real 1-Wire timing: 1us = 50 ticks.
us=50; PIN=0
def SET(p,h,d): return (1<<28)|(p<<24)|((1 if h else 0)<<16)|(d&0xFFFF)
byte=int(sys.argv[2],16)
prog=[SET(PIN,1,5*us)]                         # idle high lead
prog += [SET(PIN,0,480*us), SET(PIN,1,480*us)] # RESET: low 480us, release high 480us (presence window)
for i in range(8):                              # write byte LSB-first
    b=(byte>>i)&1
    if b: prog += [SET(PIN,0,6*us),  SET(PIN,1,64*us)]   # write-1: low 6us, high 64us
    else: prog += [SET(PIN,0,60*us), SET(PIN,1,10*us)]   # write-0: low 60us, high 10us
prog += [SET(PIN,1,20*us)]                      # idle high trail
open(sys.argv[1],"w").write("".join("%08x\n"%w for w in prog)); print(len(prog))
