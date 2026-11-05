import sys
P=50; PIN=0
def SET(p,h,d): return (1<<28)|(p<<24)|((1 if h else 0)<<16)|(d&0xFFFF)
def uart_byte(prog,b):
    prog.append(SET(PIN,0,P))
    for i in range(8): prog.append(SET(PIN,(b>>i)&1,P))
    prog.append(SET(PIN,1,P))
pid=0x50; data=[0x01,0x02,0x03]
s=pid                       # LIN enhanced checksum: carry-sum of PID+data, inverted
for d in data:
    s+=d
    if s>0xFF: s=(s&0xFF)+1
chk=(~s)&0xFF
prog=[SET(PIN,1,4*P)]
prog.append(SET(PIN,0,14*P)); prog.append(SET(PIN,1,P))
uart_byte(prog,0x55); uart_byte(prog,pid)
for d in data: uart_byte(prog,d)
uart_byte(prog,chk)
prog.append(SET(PIN,1,4*P))
open(sys.argv[1],"w").write("".join("%08x\n"%w for w in prog))
print(len(prog),"pid=0x%02X chk=0x%02X"%(pid,chk))
