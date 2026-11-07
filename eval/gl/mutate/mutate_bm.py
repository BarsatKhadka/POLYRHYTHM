#!/usr/bin/env python3
# Gate-level mutation campaign for the SUBMITTED bm (SRAM-transceiver) netlist.
# Detector = the bm thread-3 RECEIVE loopback GL test (emit a 3-bit pulse-width frame on
# pin5 and recover it through thread 3's own edge-capture unit). A mutant (pin-compatible
# cell swap in the routed netlist) is KILLED if the verdict changes from the passing
# baseline -> the gate-level receive+emit path detects the injected fault.
#   usage: python3 mutate_bm.py <bm.nl.v> <cmos5l_sane_nodff.v> <dff_init.v> [K]
import re, sys, os, subprocess, random
NL=sys.argv[1]; SANE=sys.argv[2]; DFF=sys.argv[3]; K=int(sys.argv[4]) if len(sys.argv)>4 else 16
ROOT="/Users/barsat/PE-Chip"; TB=ROOT+"/rtl/pe_mt_hs_rx_bm_t3_loopback_gl_tb.v"
SRAM=ROOT+"/rtl/sram256_behav_sim.v"; FW="/tmp/t3fw/dshot7_55.hex"
OUT="/tmp/mutbm"; os.makedirs(OUT,exist_ok=True)
src=open(NL).read()
ARGS=["+PROG="+FW,"+NBITS=3","+THR=40","+EXP=5"]
# pin-compatible swaps only (same port list), so a swap tests FUNCTION, not pin-compat
pairs=[("sg13cmos5l_nand2_1","sg13cmos5l_nor2_1"),("sg13cmos5l_and2_1","sg13cmos5l_or2_1"),
       ("sg13cmos5l_a21oi_1","sg13cmos5l_o21ai_1")]
cands=[]
for a,b in pairs:
  for m in re.finditer(r'(?m)^\s*'+re.escape(a)+r'\s+(\S+)\s*\(',src): cands.append((m.start(),a,b,m.group(1)))
random.seed(7); random.shuffle(cands); cands=cands[:K]
def run(nlfile):
  vvp=f"{OUT}/m.vvp"
  c=subprocess.run(["iverilog","-g2012","-DSIM","-DFUNCTIONAL","-o",vvp,TB,DFF,SANE,nlfile,SRAM],
                   capture_output=True,text=True)
  if c.returncode!=0: return "CFAIL"
  try:
    r=subprocess.run(["vvp",vvp]+ARGS,capture_output=True,text=True,timeout=180).stdout
  except subprocess.TimeoutExpired: return "TIMEOUT"
  finally:
    try: os.remove(vvp)
    except: pass
  v=[l for l in r.splitlines() if "TB_RESULT" in l]
  return "PASS" if (v and "PASS" in v[0]) else "FAIL"
base=run(NL); print("baseline:",base)
killed=0
for i,(pos,a,b,inst) in enumerate(cands):
  mut=src[:pos]+re.sub(re.escape(a),b,src[pos:pos+len(a)+200],count=1)+src[pos+len(a)+200:]
  mf=f"{OUT}/m{i}.nl.v"; open(mf,"w").write(mut)
  v=run(mf); k=(v!=base); killed+=k
  print(f"  mut{i:2d} {a.split('_')[1]:>5}->{b.split('_')[1]:<5} {inst[:14]:14s} {v:8s} {'KILLED' if k else 'survived'}")
  os.remove(mf)
print(f"\nBM NETLIST MUTATION (thread-3 receive-loopback detector): {killed}/{len(cands)} killed = {100*killed//max(len(cands),1)}%")
