#!/usr/bin/env python3
# Emit a Manchester frame (preamble 0x55 + SFD 0xD5 + payload) on uo_out[0], IEEE 802.3:
# bit0=HIGH then LOW, bit1=LOW then HIGH, LSB-first. 2 SET/bit. T=half-bit ticks.
import sys, os
# Half-bit period in ticks. Default 20 suits the 2-phase flop build; the 3-phase-fetch bm
# netlist needs a wider T so the sequencer keeps the appointment queue fed (set MANCH_T).
T=int(os.environ.get("MANCH_T","20")); PIN=0
def SET(pin,hi,d): return (1<<28)|(pin<<24)|((1 if hi else 0)<<16)|(d&0xFFFF)
def manch_bits(byte):  # LSB-first
    return [(byte>>i)&1 for i in range(8)]
def build(frame_bytes):
    prog=[]
    for by in frame_bytes:
        for b in manch_bits(by):
            if b==0: prog += [SET(PIN,1,T), SET(PIN,0,T)]   # HIGH then LOW
            else:    prog += [SET(PIN,0,T), SET(PIN,1,T)]   # LOW then HIGH
    prog.append(SET(PIN,0,T))   # trailing low so the last half-bit closes
    return prog
if __name__=="__main__":
    outdir=sys.argv[1] if len(sys.argv)>1 else "test/manchester_ind"
    import sys as _s
    frame=[int(x,16) for x in _s.argv[2:]] if len(_s.argv)>2 else [0x55,0xD5,0xA3]
    prog=build(frame)
    with open(f"{outdir}/manch.hex","w") as f:
        for w in prog: f.write("%08x\n"%w)
    print("words=%d frame=%s"%(len(prog), " ".join("0x%02X"%b for b in frame)))
