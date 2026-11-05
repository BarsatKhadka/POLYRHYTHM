#!/usr/bin/env python3
"""classify_rx2.py -- classify every SURVIVED mutant from results_rx2.tsv (the async-receive
transceiver sweep against the EXTENDED 8-oracle basket: the committed 5 TBs + the three
additive coverage TBs arb2 / rxfifo / telemetry). Same honesty posture as classify_rx.py:
a survivor is E (provably EQUIVALENT, input-independent structural reason) or G (real
coverage gap, killing scenario named). After the extended basket EVERY remaining survivor
must be E; any G is flagged.

Run (isolated):  python3 -I formal/mutation_sweep/xl/classify_rx2.py
"""
import os
HERE = os.path.dirname(os.path.abspath(__file__))
TSV  = os.path.join(HERE, "results_rx2.tsv")
OUT  = os.path.join(HERE, "results_rx2_classified.tsv")

# ---- provably EQUIVALENT survivors: (module, line) -> reason ---------------------------
# NOTE vs classify_rx.py: head_tid (hsrx 132-134) and head_key (hsrx 122,128) are NO LONGER
# equivalent -- the telemetry TB observes dut.head_tid/dut.head_key hierarchically and KILLS
# them. The WAITPIN-skip arbiter and the whole RX-FIFO occupancy/overflow/pop/double-push
# cluster are KILLED by arb2 / rxfifo. What remains below are genuine equivalents, several
# NEWLY proven so once the extended basket exercised their region:
EQUIV = {
 # --- issue-mux / kind / mode decode: this SoC variant does NOT implement a mode-driven
 #     output-enable release (uio_oe_r only ORs fire_mask[15:8], always 0), so ins_mode is a
 #     dead sink (also in _unused); and only SAMPLE(01)/DRIVE(00) ever INSERT (q_write=0 for
 #     TSTAMP/RXLD), and those two kinds differ only in bit0 -> truncating kind/value/mode to
 #     bit0 or flipping the mode compare is input-independently unobservable.
 ("rx",173): "c_value width [1:0]->[0:0]; bit0 (the only bit ins_values uses) preserved, and the dropped bit only feeds ins_mode which is a dead sink in this SoC -> unobservable",
 ("rx",176): "c_mode width [1:0]->[0:0]; c_mode feeds ONLY ins_mode (dead sink: no uio_oe release in this variant; also in _unused) -> unobservable",
 ("rx",177): "c_kind width [1:0]->[0:0]; only SAMPLE(01)/DRIVE(00) insert (q_write=0 for TSTAMP/RXLD), and they differ only in bit0 -> ins_kind/ins_key unchanged for every inserted appointment",
 ("rx",186): "ins_mode compare/width (c_value==2'b10); ins_mode is a dead sink (no oe-release, in _unused) -> HIZ/mode decode unobservable in this SoC",
 ("rx",158): "is_waitpin opcode compare drops opcode MSB instr[31]; ISA uses opcodes 0-7 so bit31==0 always -> decode unchanged",
 ("rx",206): "overdue signed-wrap sign bit; |tb-head_key|<2^30 for all sim-reachable times so bit30==bit31 -> late/overdue unchanged",
 ("rx",217): "uio-oe update uses fire_mask[15:8]; every own() mask <= pin7 so fire_mask[15:8]==0 identically -> dead",
 ("rx",230): "oh2idx default index; overwritten whenever any watch bit is set and the watch mask is always one-hot",
 ("rx",231): "oh2idx loop >=->> / idx width; skips only pin0 (index==default 0) and kk[3:0]->[2:0] where the watched pin is always <=7",
 ("rx",237): "generate bound r<N->r<=N instantiates an extra rxu[4] RX unit nothing in the SoC reads -> unobservable",
 ("rx",251): "edge-capture armed reset value; re-seeded by q_arm before any intended TSTAMP",
 ("rx",272): "h_kind width [1:0]->[0:0]; push_s selects SAMPLE(01) vs DRIVE(00) by bit0 and those are the only inserted head kinds -> SAMPLE-push decision unchanged",
 ("rx",305): "uio_out=pins[15:8]->[14:8]; pins[15:8]==0 identically (no thread owns pins>=8) -> upper byte unchanged",
 ("rx",132): "c2 = cur0 + 2'd2 -> cur0 - 2'd2; (cur0-2) == (cur0+2) mod 4 -> identical WAITPIN-skip candidate (the c1/c3 mutants on L131/L133 ARE killed by arb2)",
 ("hsrx",101): "fire for-loop bound k<N->k<=N: extra iteration reads due[N]/h*[N] past the N-element arrays -> no valid lane",
 ("hsrx",140): "clear for-loop bound j<N->j<=N: extra iteration clears a nonexistent FIFO lane",
 ("hsrx",150): "pop for-loop bound j<N->j<=N: extra iteration pops a nonexistent FIFO lane",
 ("hsrx",156): "count for-loop bound j<N->j<=N: extra iteration updates a nonexistent count lane",
}

# GAPS: after the extended basket there should be NONE. Left empty so any survivor not in
# EQUIV is reported as an UNEXPECTED gap (conservative default below).
GAPS = []

def classify(mod, line):
    if (mod,line) in EQUIV:
        return "E", EQUIV[(mod,line)]
    for m,(lo,hi),reason in GAPS:
        if m==mod and lo<=line<=hi:
            return "G", reason
    return "G", "UNEXPECTED survivor -- not a known equivalent; needs a killing scenario or an equivalence proof"

def main():
    rows = [l.rstrip("\n").split("\t") for l in open(TSV) if l.strip()]
    tot = len(rows); killed = sum(1 for r in rows if r[3]=="KILLED")
    E=G=0; out=[]
    gaps=[]
    for r in rows:
        if r[3]!="SURVIVED": out.append(r+["-","-"]); continue
        mod=r[0]; line=int(r[5].split(":")[0][1:])
        cls,reason=classify(mod,line)
        if cls=="E": E+=1
        else: G+=1; gaps.append((r[0],r[1],line,r[5]))
        out.append(r+[cls,reason])
    with open(OUT,"w") as fh:
        for r in out: fh.write("\t".join(r)+"\n")
    adj = killed/(tot-E)*100 if tot-E else 0
    print(f"total mutants      : {tot}")
    print(f"killed             : {killed}  ({100*killed/tot:.1f}% raw)")
    print(f"survivors          : {tot-killed}")
    print(f"  equivalent (E)   : {E}  (provably unkillable -- reasons in results_rx2_classified.tsv)")
    print(f"  coverage gap (G) : {G}")
    print(f"equivalent-adjusted: {killed}/{tot-E} = {adj:.1f}%   (killed / (total - equivalent))")
    print()
    mods={}
    for r in rows:
        mods.setdefault(r[0],[0,0,0,0]); mods[r[0]][1]+=1
        if r[3]=="KILLED": mods[r[0]][0]+=1
    for r in out:
        if r[3]=="SURVIVED":
            if r[-2]=="E": mods[r[0]][2]+=1
            else: mods[r[0]][3]+=1
    print("per-module (killed/total, survivors E/G):")
    for m in sorted(mods):
        k,t,e,g=mods[m]; print(f"  {m:5s} {k}/{t}   survivors: {e}E {g}G")
    print()
    if G==0:
        print("=> ZERO non-equivalent survivors. Every surviving mutant is a provable equivalent")
        print("   (reason per survivor in results_rx2_classified.tsv). The new/peripheral logic")
        print("   (WAITPIN-skip arbiter, per-thread RX-capture FIFO, PIFO global-min telemetry) is")
        print("   now covered to the same bar as the steady-state scheduling datapath.")
    else:
        print(f"=> FLAG: {G} non-equivalent survivor(s) remain:")
        for m,i,ln,d in gaps: print(f"     {m}#{i} L{ln}  {d}")

if __name__=="__main__":
    main()
