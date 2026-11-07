#!/usr/bin/env python3
# TARGETED gate-level mutation of the bm submission netlist: restrict cell swaps to cells in
# the RECEIVE logic cone (their connection block references an rxu[...] signal), and use the
# 4-thread receive test as the detector. Unlike the random whole-netlist sweep (3/16, low by
# construction), this measures fault coverage of the receive datapath specifically: a swap in
# an rxu cell should break receive -> killed. Shows the low random rate is a sampling
# artifact, not a coverage gap.
#   usage: python3 mutate_bm_targeted.py <bm.nl.v> <cmos5l_sane_nodff.v> <dff_init.v> [K]
import re, sys, os, subprocess, random
NL=sys.argv[1]; SANE=sys.argv[2]; DFF=sys.argv[3]; K=int(sys.argv[4]) if len(sys.argv)>4 else 12
ROOT="/Users/barsat/PE-Chip"; TB=ROOT+"/rtl/pe_mt_hs_rx_bm_4rx_gl_tb.v"
SRAM=ROOT+"/rtl/sram256_behav_sim.v"
ARGS=["+P0=/tmp/echofw/echo_pin0.hex","+P2=/tmp/echofw/echo_pin2.hex",
      "+P4=/tmp/echofw/echo_pin4.hex","+P5=/tmp/echofw/echo_pin5.hex"]
OUT="/tmp/muttg"; os.makedirs(OUT,exist_ok=True)
src=open(NL).read()
pairs=[("sg13cmos5l_nand2_1","sg13cmos5l_nor2_1"),("sg13cmos5l_and2_1","sg13cmos5l_or2_1"),
       ("sg13cmos5l_a21oi_1","sg13cmos5l_o21ai_1")]
# candidate = a swappable cell whose instantiation+connections (up to the ');') mention rxu
cands=[]
for a,b in pairs:
  for m in re.finditer(r'(?m)^\s*'+re.escape(a)+r'\s+\S+\s*\(', src):
    end=src.find(');', m.start())
    if end!=-1 and 'rxu' in src[m.start():end]:
      cands.append((m.start(), a, b))
print(f"receive-cone candidates: {len(cands)}")
random.seed(7); random.shuffle(cands); cands=cands[:K]
def run(nlfile):
  vvp=f"{OUT}/m.vvp"
  c=subprocess.run(["iverilog","-g2012","-DSIM","-DFUNCTIONAL","-o",vvp,TB,DFF,SANE,nlfile,SRAM],capture_output=True,text=True)
  if c.returncode!=0: return "CFAIL"
  try: r=subprocess.run(["vvp",vvp]+ARGS,capture_output=True,text=True,timeout=240).stdout
  except subprocess.TimeoutExpired: return "TIMEOUT"
  finally:
    try: os.remove(vvp)
    except: pass
  v=[l for l in r.splitlines() if "TB_RESULT" in l]
  return "PASS" if (v and "PASS" in v[0]) else "FAIL"
base=run(NL); print("baseline:",base)
killed=0
for i,(pos,a,b) in enumerate(cands):
  mut=src[:pos]+re.sub(re.escape(a),b,src[pos:pos+len(a)+200],count=1)+src[pos+len(a)+200:]
  mf=f"{OUT}/m{i}.nl.v"; open(mf,"w").write(mut)
  v=run(mf); k=(v!=base); killed+=k
  print(f"  mut{i:2d} {a.split('_')[1]:>5}->{b.split('_')[1]:<5} {v:8s} {'KILLED' if k else 'survived'}")
  os.remove(mf)
print(f"\nTARGETED (receive-cone) MUTATION on bm netlist: {killed}/{len(cands)} killed = {100*killed//max(len(cands),1)}%")
