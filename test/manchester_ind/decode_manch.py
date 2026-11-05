#!/usr/bin/env python3
# INDEPENDENT from-spec IEEE-802.3 Manchester decoder. Reads VCD LINE0=uo_out[0],
# recovers the half-bit period T from the shortest transition interval, locks the bit
# grid, and decodes each bit by the DIRECTION of its mid-bit transition
# (lo->hi = 1, hi->lo = 0). Assembles bytes LSB-first. Does NOT import the emitter.
import sys
def vcd_line0(path):
    code=None; scale=1.0; tr=[]; t=0
    for ln in open(path):
        ln=ln.strip()
        if ln.startswith("$timescale"):
            for tok in ln.split():
                if tok.endswith("ps"): scale=0.001
                elif tok.endswith("ns"): scale=1.0
        if ln.startswith("$var") and " LINE0 " in ln: code=ln.split()[3]
        elif ln.startswith("#"): t=int(ln[1:])
        elif code and len(ln)==2 and ln[1]==code and ln[0] in "01": tr.append((t*scale,int(ln[0])))
    return tr
def decode(tr):
    tr=[(t,int(v)) for (t,v) in tr]
    if len(tr)<4: return None,"too few transitions"
    # skip the leading idle (SPI-load) gap: the frame starts at the transition
    # following the LARGEST inter-transition gap.
    gaps=[tr[i+1][0]-tr[i][0] for i in range(len(tr)-1)]
    start_idx=max(range(len(gaps)), key=lambda i: gaps[i])+1
    frame=tr[start_idx:]
    if len(frame)<4: return None,"frame too short after idle skip"
    # T = shortest gap within the frame (a half-bit)
    fg=sorted(frame[i+1][0]-frame[i][0] for i in range(len(frame)-1))
    T=fg[0]
    m0=frame[0][0]   # first mid-bit transition = mid-bit of bit 0
    end=frame[-1][0]
    def level_at(ts):
        lv=0
        for (tt,v) in tr:
            if tt<=ts: lv=v
            else: break
        return lv
    # 2nd-half level of bit k (center) = m0 + k*2T + T/2 : IEEE bit1 ends high, bit0 low
    bits=[]; k=0
    while True:
        c=m0 + k*2*T + 0.5*T
        if c>end+0.5*T: break
        bits.append(level_at(c)); k+=1
    # assemble LSB-first bytes
    out=[]
    for i in range(0,len(bits)-7,8):
        by=0
        for j in range(8): by |= (bits[i+j]&1)<<j
        out.append(by)
    return out,None
if __name__=="__main__":
    tr=vcd_line0(sys.argv[1]); exp=[int(x,16) for x in sys.argv[2:]]
    out,err=decode(tr)
    if err: print("  FAIL",err); sys.exit(1)
    got=out[:len(exp)]
    print("  decoded bytes:", " ".join("0x%02X"%b for b in got), " expected:", " ".join("0x%02X"%b for b in exp))
    if got==exp: print("  PASS (independent IEEE-Manchester decode == emitted frame)"); sys.exit(0)
    else: print("  FAIL (mismatch)"); sys.exit(1)
