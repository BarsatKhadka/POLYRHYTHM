#!/usr/bin/env python3
# Netlist (gate-level) mutation campaign for the SUBMITTED transceiver netlist.
# Swaps a pin-compatible cell (nand2<->nor2, and2<->or2, a21oi<->o21ai) in the routed
# GATE NETLIST, then runs the FULL functional GL suite (loopback + 4-thread receive +
# CRC-0x7711). A mutant is KILLED if ANY test's verdict changes from the passing baseline
# -> the gate-level suite detects the fault injected into the signed-off netlist.
import re, sys, os, subprocess, random
NL=sys.argv[1]; SANE=sys.argv[2]; K=int(sys.argv[3]) if len(sys.argv)>3 else 12
OUT="/tmp/mut"; os.makedirs(OUT,exist_ok=True)
src=open(NL).read()
# the functional GL suite: (name, tb, args)
SUITE=[
 ("loopback","eval/gl/tb/pe_mt_hs_rx_t3_loopback_gl_tb.v",
   ["+PROG=/tmp/t3fw/dshot7_55.hex","+NBITS=3","+THR=30","+EXP=5"]),
 ("fourrx","eval/gl/tb/pe_mt_hs_rx_4rx_gl_tb.v",
   ["+P0=/tmp/echofw/echo_pin0.hex","+P1=/tmp/echofw/echo_pin1.hex","+P4=/tmp/echofw/echo_pin4.hex","+P5=/tmp/echofw/echo_pin5.hex"]),
 ("crc8","eval/gl/tb/pe_mt_hs_rx_t3_crc_gl_tb.v",
   ["+PROG=/tmp/crcfw/crc8_t3.hex","+BIT=8","+EXP=7711","+MASK=1FFF"]),
]
pairs=[("sg13cmos5l_nand2_1","sg13cmos5l_nor2_1"),("sg13cmos5l_and2_1","sg13cmos5l_or2_1"),("sg13cmos5l_a21oi_1","sg13cmos5l_o21ai_1")]
cands=[]
for a,b in pairs:
  for m in re.finditer(r'(?m)^\s*'+re.escape(a)+r'\s+(\S+)\s*\(',src): cands.append((m.start(),a,b,m.group(1)))
random.seed(7); random.shuffle(cands); cands=cands[:K]
def runsuite(nlfile,tag):
  verdicts=[]
  for nm,tb,args in SUITE:
    vvp=f"{OUT}/{tag}_{nm}.vvp"
    c=subprocess.run(["iverilog","-g2012","-DSIM","-DFUNCTIONAL","-gspecify","-o",vvp,tb,SANE,nlfile],capture_output=True,text=True)
    if c.returncode!=0: verdicts.append("CFAIL"); continue
    try:
      r=subprocess.run(["vvp",vvp]+args,capture_output=True,text=True,timeout=240).stdout
    except subprocess.TimeoutExpired: verdicts.append("TIMEOUT"); 
    else:
      v=[l for l in r.splitlines() if "TB_RESULT" in l]
      verdicts.append(("PASS" if (v and "PASS" in v[0]) else "FAIL"))
    try: os.remove(vvp)
    except: pass
  return verdicts
base=runsuite(NL,"base"); print("baseline:",base)
killed=0
for i,(pos,a,b,inst) in enumerate(cands):
  mut=src[:pos]+re.sub(re.escape(a),b,src[pos:pos+len(a)+200],count=1)+src[pos+len(a)+200:]
  mf=f"{OUT}/m{i}.nl.v"; open(mf,"w").write(mut)
  v=runsuite(mf,f"m{i}"); k=(v!=base); killed+=k
  print(f"  mut{i:2d} {a.split('_')[1]:>5}->{b.split('_')[1]:<5} {inst[:14]:14s} {str(v):40s} {'KILLED' if k else 'survived'}")
  os.remove(mf)
print(f"\nNETLIST MUTATION (full GL suite): {killed}/{len(cands)} killed = {100*killed//max(len(cands),1)}%")
