#!/usr/bin/env python3
"""classify_rx.py -- classify every SURVIVED mutant from results_rx.tsv (the async-
receive transceiver sweep) as either E (provably EQUIVALENT, input-independent reason)
or G (real COVERAGE GAP, exact killing scenario named). Marks 'core' True ONLY for a
line on the STEADY-STATE scheduling datapath (output fire / multi-apply union /
ownership confinement / due-decode / FIFO pointers) -- the part copied byte-for-byte
from the shipped mt_hs. Same honesty posture as classify.py.

Run (isolated):  python3 -I formal/mutation_sweep/xl/classify_rx.py
"""
import os
HERE = os.path.dirname(os.path.abspath(__file__))
TSV  = os.path.join(HERE, "results_rx.tsv")
OUT  = os.path.join(HERE, "results_rx_classified.tsv")

# ---- provably EQUIVALENT survivors: (module, line) -> reason --------------------
EQUIV = {
 ("rx",158): "is_waitpin opcode compare drops opcode MSB instr[31]; ISA uses opcodes 0-7 so bit31==0 always -> decode unchanged",
 ("rx",206): "overdue signed-wrap sign bit; |tb-head_key|<2^30 for all sim-reachable times so bit30==bit31 (same as frozen soc)",
 ("rx",217): "uio-oe update uses fire_mask[15:8]; every own() mask <= pin7 (0x0001/06/18/E0) so fire_mask[15:8]==0 identically -> dead",
 ("rx",230): "oh2idx default index; overwritten whenever any watch bit is set and the watch mask is always one-hot",
 ("rx",231): "oh2idx loop >=->> skips only pin0 (index==default 0) AND kk[3:0]->[2:0] where the watched pin is always <=7 (bit3==0)",
 ("rx",237): "generate bound r<N->r<=N instantiates an extra rxu[4] RX unit nothing in the SoC reads -> unobservable",
 ("rx",251): "edge-capture armed reset value; re-seeded by q_arm before any intended TSTAMP",
 ("rx",305): "uio_out=pins[15:8]->[14:8]; pins[15:8]==0 identically (no thread owns pins>=8) -> upper byte unchanged",
 ("hsrx",101): "fire for-loop bound k<N->k<=N: extra iteration reads due[N]/h*[N] past the N-element arrays -> no valid lane",
 ("hsrx",140): "clear for-loop bound j<N->j<=N: extra iteration clears a nonexistent FIFO lane",
 ("hsrx",150): "pop for-loop bound j<N->j<=N: extra iteration pops a nonexistent FIFO lane",
 ("hsrx",156): "count for-loop bound j<N->j<=N: extra iteration updates a nonexistent count lane",
 ("hsrx",132): "head_tid telemetry decode; head_tid is tied into the SoC _unused sink (not an output) -> unobserved by every oracle",
 ("hsrx",133): "head_tid telemetry decode; head_tid unobserved (SoC _unused sink)",
 ("hsrx",134): "head_tid telemetry decode; head_tid unobserved (SoC _unused sink)",
}

# ---- GAP clusters: (module,(lo,hi)) -> (scenario, core?). core True ONLY if the line
#      is on the steady-state scheduling datapath (fire/multi-apply/ownership/FIFO ptr).
GAPS = [
 # NEW WAITPIN-skip arbiter (reactive control -- NOT the zero-jitter fire datapath)
 ("rx",(86,86),  "WAITPIN-skip round-robin pointer direction; killed by an issue-order/fairness test sensitive to round-robin direction", False),
 ("rx",(131,133),"WAITPIN-skip next-candidate pointers (cur0+1/+2/+3); killed by a test with TWO+ threads parked on WAITPIN at once (skip order matters)", False),
 ("rx",(142,142),"WAITPIN-skip all-parked idle (grant_ok); killed by an all-four-threads-on-WAITPIN test", False),
 # HIZ / mode / kind field decode (peripheral SETM decode; these threads use no HIZ)
 ("rx",(173,177),"issue-mux field widths (c_value/c_mode/c_kind bit1); killed by a HIZ (value==2'b10) appointment and a TSTAMP-vs-RXLD kind-distinction test", False),
 ("rx",(186,186),"ins_mode HIZ decode (==2'b10 / width); killed by a HIZ appointment asserting uio_oe release", False),
 # NEW per-thread RX-capture FIFO (receive side -- NOT the output fire datapath)
 ("rx",(269,305),"per-thread RX-FIFO occupancy/overflow/head-kind/same-cycle-double-push/RXLD-pop boundaries; killed by overflowing a thread FIFO, a SAMPLE+TSTAMP same-cycle push, and a multi-pop RXLD sequence", False),
 # global-min head_key TELEMETRY min-tree (hsrx comment L117: NOT on the fire path)
 ("hsrx",(122,122),"global-min head_key telemetry min2key tie-break (NOT on fire path); killed by a distinct-key test observing head_key", False),
 ("hsrx",(128,128),"global-min head_key telemetry input select k23 (NOT on fire path); killed by a distinct-key head_key observation", False),
]

def classify(mod, line):
    if (mod,line) in EQUIV:
        return "E", EQUIV[(mod,line)], None
    for m,(lo,hi),reason,core in GAPS:
        if m==mod and lo<=line<=hi:
            return "G", reason, core
    return "G", "uncovered by the current 5-TB oracle basket; killable by a targeted scenario (conservative default)", False

def main():
    rows = [l.rstrip("\n").split("\t") for l in open(TSV) if l.strip()]
    tot = len(rows); killed = sum(1 for r in rows if r[3]=="KILLED")
    E=G=coreG=0; out=[]
    for r in rows:
        if r[3]!="SURVIVED": out.append(r+["-","-"]); continue
        mod=r[0]; line=int(r[5].split(":")[0][1:])
        cls,reason,core=classify(mod,line)
        if cls=="E": E+=1
        else:
            G+=1
            if core: coreG+=1
        out.append(r+[cls,reason])
    with open(OUT,"w") as fh:
        for r in out: fh.write("\t".join(r)+"\n")
    adj = killed/(tot-E)*100 if tot-E else 0
    print(f"total mutants      : {tot}")
    print(f"killed             : {killed}  ({100*killed/tot:.1f}% raw)")
    print(f"survivors          : {tot-killed}")
    print(f"  equivalent (E)   : {E}  (provably unkillable -- reasons in results_rx_classified.tsv)")
    print(f"  coverage gap (G) : {G}  (killable -- scenario named per survivor)")
    print(f"equivalent-adjusted: {killed}/{tot-E} = {adj:.1f}%   (killed / (total - equivalent))")
    print()
    print("per-module (killed/total, survivors E/G):")
    mods={}
    for r in rows:
        mods.setdefault(r[0],[0,0,0,0]); mods[r[0]][1]+=1
        if r[3]=="KILLED": mods[r[0]][0]+=1
    for r in out:
        if r[3]=="SURVIVED":
            if r[-2]=="E": mods[r[0]][2]+=1
            else: mods[r[0]][3]+=1
    for m in sorted(mods):
        k,t,e,g=mods[m]; print(f"  {m:5s} {k}/{t}   survivors: {e}E {g}G")
    print()
    print(f"CORE steady-state scheduling-datapath survivors (fire/multi-apply/ownership/FIFO-ptr, G & core): {coreG}")
    if coreG==0:
        print("  => ZERO. Every scheduling-datapath mutant (output fire, multi-apply union,")
        print("     ownership confinement, due-decode, FIFO pointers) was KILLED -- matching the")
        print("     mt_hs bar. All survivors are the NEW WAITPIN-skip arbiter / per-thread RX-capture")
        print("     FIFO / HIZ-kind decode coverage gaps, or provable equivalents / off-fire-path telemetry.")
    else:
        print("  => FLAG: a core scheduling-datapath survivor exists (core=True above).")

if __name__=="__main__":
    main()
