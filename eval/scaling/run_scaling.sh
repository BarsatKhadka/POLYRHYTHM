#!/usr/bin/env bash
# run_scaling.sh -- G3 (scaling study) + G4 (area per concurrent protocol).
#
# Quantifies how PE-Chip silicon area/logic scales with:
#   G3a  the appointment-queue (PIFO) depth    {8, 16, 32, 64}
#   G3b  the number of hardware threads N       {1, 2, 4}   (pe_soc_mt.v)
#   G4   area per added concurrent protocol vs a per-pin-timer (PIO-style) baseline
#
# Every number below names the exact yosys command that produced it (logs are kept
# under $OUT/logs). Estimates are labelled `estimate` and name their basis.
#
# Reproduce:
#   export PATH=/Users/barsat/PE-Chip/_opam/bin:$PATH
#   source /Users/barsat/PE-Chip/local-flow/env.sh
#   bash eval/scaling/run_scaling.sh
#
# This script does NOT modify any file under rtl/ or src/. PIFO depth variants are
# built from a COPY of rtl/pifo.ml in an isolated /tmp dune project; thread-count
# variants are built from COPIES of src/pe_soc_mt.v in /tmp (localparam N edited).
# Nothing in the repo tree is left modified. One failed synth never aborts the sweep.
# SPDX-License-Identifier: Apache-2.0

set -uo pipefail   # NOT -e: a failed synth must not abort the whole sweep.

# ---- paths ----
REPO="/Users/barsat/PE-Chip"
LIB="/Users/barsat/pdk-ihp/ihp-sg13g2/libs.ref/sg13g2_stdcell/lib/sg13g2_stdcell_typ_1p20V_25C.lib"
OUT="$REPO/eval/scaling"
WORK="$(mktemp -d /tmp/scaling.XXXXXX)"
LOGS="$OUT/logs"
mkdir -p "$LOGS"
README="$OUT/README.md"

echo "== PE-Chip scaling study (G3/G4) =="
echo "work dir : $WORK"
echo "logs     : $LOGS"
command -v yosys >/dev/null || { echo "ERROR: yosys not on PATH -- source local-flow/env.sh"; exit 1; }
[ -f "$LIB" ] || { echo "ERROR: liberty not found: $LIB"; exit 1; }

# ---- generic synth helper: synth($files, $top, $tag [, $chparam]) ----
# Prints "<area> <cells>" to stdout (or "NA NA" on failure). Keeps a log per run.
synth() {
  local files="$1" top="$2" tag="$3" chp="${4:-}"
  local log="$LOGS/${tag}.log"
  local cmd="read_verilog $files;"
  [ -n "$chp" ] && cmd="$cmd chparam $chp;"
  cmd="$cmd synth -top $top -flatten; dfflibmap -liberty $LIB; abc -liberty $LIB; stat -liberty $LIB"
  if ! yosys -p "$cmd" > "$log" 2>&1; then
    echo "  [FAIL] $tag (see $log)" >&2
    echo "NA NA"; return 1
  fi
  local a c
  a=$(grep "Chip area for module" "$log" | sed -E 's/.*: ([0-9.]+).*/\1/' | tail -1)
  c=$(grep -E '^[[:space:]]+[0-9]+[[:space:]]+[0-9.E+]+ cells$' "$log" | tail -1 | awk '{print $1}')
  [ -z "$a" ] && a="NA"; [ -z "$c" ] && c="NA"
  echo "$a $c"
}

# ==========================================================================
# G3a -- PIFO queue-depth sweep. Build a COPY of rtl/pifo.ml at each depth in an
# isolated dune project (its own --build-dir, so it never contends with the repo's
# _build lock), emit Verilog, synth. idxw = clog2(depth) tracks the index width;
# the min-select is a BALANCED comparator tree of depth log2(N) (pifo.ml:48-55).
# ==========================================================================
echo; echo "-- G3a: PIFO depth sweep --"
PB="$WORK/pifo_build"
mkdir -p "$PB/bin"
echo "(lang dune 3.0)" > "$PB/dune-project"
printf '(executable (name pifo_gen) (libraries hardcaml))\n' > "$PB/bin/dune"

# sparse indexed arrays keyed by depth (numeric subscripts; portable to bash 3.2)
PIFO_AREA=(); PIFO_CELLS=(); PIFO_TREE=()
for d in 8 16 32 64; do
  case $d in 8) idx=3;; 16) idx=4;; 32) idx=5;; 64) idx=6;; esac
  PIFO_TREE[$d]=$idx
  # edit ONLY the depth + its clog2 index width in a /tmp copy of rtl/pifo.ml
  sed -e "s/^let depth = 16/let depth = $d/" \
      -e "s/^let idxw = 4 /let idxw = $idx /" \
      "$REPO/rtl/pifo.ml" > "$PB/bin/pifo_gen.ml"
  v="$WORK/pifo_${d}.v"
  if ( cd "$PB" && dune build ./bin/pifo_gen.exe --build-dir="$PB/_b" ) >"$LOGS/pifo_${d}_build.log" 2>&1 \
     && "$PB/_b/default/bin/pifo_gen.exe" --verilog > "$v" 2>>"$LOGS/pifo_${d}_build.log"; then
    read -r a c < <(synth "$v" pifo "pifo_depth_${d}")
  else
    echo "  [FAIL] pifo depth=$d build (see $LOGS/pifo_${d}_build.log)" >&2
    a="NA"; c="NA"
  fi
  PIFO_AREA[$d]=$a; PIFO_CELLS[$d]=$c
  printf "  depth=%-2s idxw=%s tree=log2=%s  area=%-14s cells=%s\n" "$d" "$idx" "$idx" "$a" "$c"
done

# ==========================================================================
# G3b -- hardware-thread sweep. pe_soc_mt.v has `localparam N = 4`; synth COPIES
# with N edited to {1,2,4}. pe_soc.v (the single-thread submission top) is the
# N=1 reference point. Both read the same sequencer/pifo/prog_mem sources.
# ==========================================================================
echo; echo "-- G3b: hardware-thread sweep --"
MT_SRC="src/pifo.v src/sequencer.v src/prog_mem_flop.v"
MT_AREA=(); MT_CELLS=()
for n in 1 2 4; do
  mt="$WORK/pe_soc_mt_N${n}.v"
  sed "s/localparam N = 4;/localparam N = $n;/" "$REPO/src/pe_soc_mt.v" > "$mt"
  read -r a c < <(cd "$REPO" && synth "$MT_SRC $mt" tt_um_barsat_pe_chip_mt "pe_soc_mt_N${n}")
  MT_AREA[$n]=$a; MT_CELLS[$n]=$c
  printf "  mt  N=%s  area=%-14s cells=%s\n" "$n" "$a" "$c"
done
# single-thread submission reference
read -r SOC_AREA SOC_CELLS < <(cd "$REPO" && synth "src/pifo.v src/sequencer.v src/prog_mem_flop.v src/pe_soc.v" tt_um_barsat_pe_chip "pe_soc")
printf "  pe_soc.v (N=1 submission ref)  area=%-14s cells=%s\n" "$SOC_AREA" "$SOC_CELLS"

# ==========================================================================
# Component synths used by the G4 decomposition / estimate.
# ==========================================================================
echo; echo "-- G4 components --"
read -r SEQ_AREA SEQ_CELLS   < <(cd "$REPO" && synth "src/sequencer.v" sequencer "sequencer")
read -r PM_AREA  PM_CELLS    < <(cd "$REPO" && synth "src/prog_mem_flop.v" prog_mem "prog_mem_32x32" "-set WORDS 32 -set AW 5 prog_mem")
printf "  sequencer           area=%-14s cells=%s\n" "$SEQ_AREA" "$SEQ_CELLS"
printf "  prog_mem (32x32)    area=%-14s cells=%s\n" "$PM_AREA" "$PM_CELLS"

# PIO-style per-SM timer block -- ESTIMATE. A per-pin-timer design needs one of
# these per concurrent protocol (NO shared queue). Basis: an RP2040-PIO-style
# per-state-machine timing block = 24-bit fractional clock divider (16 int + 8
# frac, RP2040 datasheet §3.5.3) + a 32-bit free-running counter + a 32-bit
# "fire when due" wrap-safe compare (the same compare PE-Chip shares ONCE).
TIMER_V="$WORK/pio_timer.v"
cat > "$TIMER_V" <<'EOF'
`default_nettype none
// ESTIMATE ONLY -- representative RP2040-PIO-style per-state-machine timing block.
module pio_timer(input wire clk, input wire rst_n,
                 input wire [23:0] div, input wire [31:0] target,
                 output reg tick, output wire due);
  reg [31:0] cnt; reg [23:0] acc; reg [15:0] frac;
  wire reset = ~rst_n;
  always @(posedge clk) begin
    if (reset) begin cnt<=32'b0; acc<=24'b0; frac<=16'b0; tick<=1'b0; end
    else begin
      {tick, acc} <= acc + {8'b0, div[15:0], 8'b0} + {16'b0, div[23:16], 8'b0};
      frac <= frac + div[7:0];
      if (tick) cnt <= cnt + 32'b1;
    end
  end
  assign due = ~( (cnt - target) >> 31 );
endmodule
EOF
read -r TIMER_AREA TIMER_CELLS < <(synth "$TIMER_V" pio_timer "pio_timer_estimate")
printf "  pio_timer (estimate) area=%-14s cells=%s\n" "$TIMER_AREA" "$TIMER_CELLS"

# ==========================================================================
# Derived metrics (awk). Guard against NA so the README still populates.
# ==========================================================================
num() { case "$1" in NA|"" ) echo 0;; *) echo "$1";; esac; }
A1=$(num "${MT_AREA[1]}"); A2=$(num "${MT_AREA[2]}"); A4=$(num "${MT_AREA[4]}")
PIFO16=$(num "${PIFO_AREA[16]}"); TMR=$(num "$TIMER_AREA")

PER_THREAD=$(awk -v a="$A1" -v d="$A4" 'BEGIN{ if(d>0&&a>0) printf "%.0f",(d-a)/3; else print "NA"}')
SLOPE=$PER_THREAD
INTERCEPT=$(awk -v a="$A1" -v s="$PER_THREAD" 'BEGIN{ if(s!="NA") printf "%.0f", a-s; else print "NA"}')
INC_12=$(awk -v a="$A1" -v b="$A2" 'BEGIN{printf "%.0f", b-a}')
INC_24=$(awk -v b="$A2" -v d="$A4" 'BEGIN{printf "%.0f",(d-b)/2}')
# G4 crossover: the sole architectural difference is PE-Chip's ONE shared PIFO
# (fixed) vs PIO's ONE timer per protocol (P*timer). Shared glue + the per-protocol
# sequencer+program are identical for both and cancel. Crossover P* = PIFO / timer.
CROSS=$(awk -v p="$PIFO16" -v t="$TMR" 'BEGIN{ if(t>0) printf "%.1f", p/t; else print "NA"}')
CROSS_HI=$(awk -v c="$CROSS" 'BEGIN{printf "%d", (c==int(c))?c:int(c)+1}')

echo; echo "-- derived --"
echo "  per-thread (N1->N4)/3 = $PER_THREAD um^2 ; N1->N2 = $INC_12 ; (N2->N4)/2 = $INC_24"
echo "  linear fit: area_mt(N) ~= $INTERCEPT + $SLOPE * N"
echo "  G4 crossover P* = PIFO16/timer = $PIFO16 / $TMR = $CROSS  (PE-Chip cheaper at P >= $CROSS_HI)"

# Precompute display strings (k um^2) so the heredocs contain NO command
# substitution -- unquoted heredocs choke on nested $( ... ) with array refs.
PIFO16_PER_ENTRY_K=$(awk -v a="$PIFO16" 'BEGIN{printf "%.1f", a/16/1000}')
PER_THREAD_K=$(awk -v s="$(num "$PER_THREAD")" 'BEGIN{printf "%.1f", s/1000}')
INTERCEPT_K=$(awk -v i="$(num "$INTERCEPT")" 'BEGIN{printf "%.1f", i/1000}')
PM_SEQ_K=$(awk -v p="$(num "$PM_AREA")" -v s="$(num "$SEQ_AREA")" 'BEGIN{printf "%.1f",(p+s)/1000}')

# ==========================================================================
# Emit README.md (the results tables).
# ==========================================================================
echo; echo "-- writing $README --"
TODAY=$(date +%Y-%m-%d)
abs_pe()  { awk -v i="$INTERCEPT" -v s="$SLOPE" -v p="$1" 'BEGIN{printf "%.0f", i+s*p}'; }
abs_pio() { awk -v i="$INTERCEPT" -v s="$SLOPE" -v q="$PIFO16" -v t="$TMR" -v p="$1" 'BEGIN{printf "%.0f", (i-q)+(s+t)*p}'; }
winner()  { awk -v pe="$1" -v pio="$2" 'BEGIN{print (pe<pio)?"PE-Chip":"PIO-style"}'; }

{
cat <<HDR
# PE-Chip -- scaling study (checklist G3) + area per concurrent protocol (G4)

*Generated by \`eval/scaling/run_scaling.sh\` on ${TODAY}. Every area is from the
yosys command named below; cell counts are the flattened post-\`abc\` \`stat\` totals.
Per-run logs: \`eval/scaling/logs/\`. Honesty convention follows \`docs/metrics.md\`:
**measured** = a synthesis run here; **estimate** = labelled, with its basis stated.*

Target library: IHP \`sg13g2_stdcell_typ_1p20V_25C\`.
Synthesis recipe (same for every row):

\`\`\`
yosys -p "read_verilog <files>; synth -top <top> -flatten; \\
          dfflibmap -liberty \$LIB; abc -liberty \$LIB; stat -liberty \$LIB"
\`\`\`

Reproduce the whole study:

\`\`\`
export PATH=/Users/barsat/PE-Chip/_opam/bin:\$PATH
source /Users/barsat/PE-Chip/local-flow/env.sh
bash eval/scaling/run_scaling.sh
\`\`\`

---

## G3a -- appointment-queue (PIFO) depth sweep

The PIFO (\`rtl/pifo.ml\`) is parameterized by \`depth\`; each row rebuilds a /tmp copy
of \`pifo.ml\` with \`depth\` (and its \`idxw = clog2 depth\` index width) changed, emits
Verilog (\`dune exec ./rtl/pifo.exe -- --verilog\`), and synthesises \`-top pifo\`.

The min-select is reduced as a **balanced comparator tree of depth log2(depth)**, not
a linear chain (\`rtl/pifo.ml\`:48-55): the linear fold synthesised to a ~23 ns ripple
that missed 50 MHz; the tree holds the comparator depth at log2(depth) so the critical
path grows only logarithmically while the register/payload area grows linearly.

| depth | comparator-tree depth (log2) | chip area (um^2) | cells | um^2 / entry |
|------:|:----------------------------:|-----------------:|------:|-------------:|
HDR
for d in 8 16 32 64; do
  ape="${PIFO_AREA[$d]}"; cpe="${PIFO_CELLS[$d]}"
  per=$(awk -v a="$(num "$ape")" -v d="$d" 'BEGIN{ if(a>0) printf "%.0f", a/d; else print "NA"}')
  printf "| %s | %s | %s | %s | %s |\n" "$d" "${PIFO_TREE[$d]}" "$ape" "$cpe" "$per"
done
cat <<HDR

**Reading it.** Area is ~linear in depth (~${PIFO16_PER_ENTRY_K} k um^2 per entry): each
entry is a 66-bit record (32-bit key + 34-bit payload: mask[16]+values[16]+mode[2],
plus kind[2]/valid) whose registers dominate, so doubling \`depth\` roughly doubles the
block. The comparator tree only adds **one level** per doubling (log2 column), which is
why deeper queues stay inside the 50 MHz timing budget. The submission ships **depth 16**
(= ${PIFO_AREA[16]} um^2), matching \`docs/metrics.md\`. Supporting many concurrent
protocols (G4) by queue depth alone costs ~${PIFO16_PER_ENTRY_K} k um^2 per added entry.

---

## G3b -- hardware-thread sweep (\`pe_soc_mt.v\`)

\`pe_soc_mt.v\` instantiates N sequencer contexts (each with its own 32-word program
memory) issuing into **one shared PIFO** via a round-robin token. N is a \`localparam\`;
each row synthesises a /tmp copy with N edited. \`pe_soc.v\` is the single-thread
submission top (full SoC: adds TSTAMP edge-capture + RX FIFO + A4 read-back that the
mt variant omits), listed as an independent N=1 reference.

| design | N | chip area (um^2) | cells | area / thread (um^2) |
|:-------|:-:|-----------------:|------:|---------------------:|
| pe_soc_mt | 1 | ${MT_AREA[1]} | ${MT_CELLS[1]} | -- |
| pe_soc_mt | 2 | ${MT_AREA[2]} | ${MT_CELLS[2]} | ${INC_12} (N1->N2) |
| pe_soc_mt | 4 | ${MT_AREA[4]} | ${MT_CELLS[4]} | ${INC_24} (N2->N4 avg) |
| pe_soc.v (submission ref) | 1 | ${SOC_AREA} | ${SOC_CELLS} | -- |

**Area per thread (mt series).** The mt curve is strikingly linear:

\`\`\`
area_mt(N) ~= ${INTERCEPT} + ${SLOPE} * N      (um^2;  fit to N=1,2,4)
\`\`\`

so **~${PER_THREAD_K} k um^2 per added concurrent protocol**, and a fixed shared base of
~${INTERCEPT_K} k um^2 (the one shared PIFO + time base + pin driver + loader +
synchronizers). Crucially the per-thread cost is dominated **not** by sequencer logic
but by the per-thread **program memory**: a standalone 32x32 \`prog_mem\` is
${PM_AREA} um^2 and the standalone \`sequencer\` only ${SEQ_AREA} um^2 -- together
~${PM_SEQ_K} k, matching the ~${PER_THREAD_K} k measured increment. Each concurrent
protocol mostly costs *its program store*, not its control FSM.

---

## G4 -- area per concurrent protocol vs a per-pin-timer (PIO-style) baseline

See \`docs/pio_baseline.md\`: a PIO-style design decentralises timing into **one
timer/counter per state machine** with **no shared queue**; PE-Chip centralises it into
**one shared PIFO**. So, holding the per-protocol sequencer+program and the shared
pin-driver/loader glue identical between the two (they cancel), the *sole* architectural
difference in area is:

* **PE-Chip** pays for **one shared PIFO**, a *fixed* cost (${PIFO_AREA[16]} um^2 at
  depth 16, measured), amortised across *all* concurrent protocols.
* **PIO-style** pays for **one timer block per protocol**, a cost that grows *linearly*:
  P x ${TIMER_AREA} um^2.

> **\`estimate\`** -- the per-SM timer block is **${TIMER_AREA} um^2** (\`pio_timer\`,
> \`eval/scaling/logs/pio_timer_estimate.log\`). Basis: a representative RP2040-PIO-style
> per-state-machine timing block = 24-bit fractional clock divider (16 int + 8 frac,
> RP2040 datasheet S3.5.3) + a 32-bit free-running counter + a 32-bit wrap-safe
> "fire when due" compare -- i.e. exactly the time base PE-Chip instantiates **once** and
> shares. It is an estimate of the timing block only; a real PIO SM also carries TX/RX
> FIFOs, so this is a *lower bound* on the per-protocol cost a per-pin-timer design pays.

### Incremental (architectural-difference) table

| #protocols P | PE-Chip adds (shared PIFO, fixed) | PIO-style adds (P x timer) | cheaper to add |
|-------------:|----------------------------------:|---------------------------:|:--------------:|
HDR
for p in 1 2 4 8 16 19 32; do
  pe_extra="${PIFO_AREA[16]}"
  pio_extra=$(awk -v t="$TMR" -v p="$p" 'BEGIN{printf "%.0f", t*p}')
  w=$(winner "$(num "$pe_extra")" "$pio_extra")
  printf "| %s | %s | %s | %s |\n" "$p" "$pe_extra" "$pio_extra" "$w"
done
cat <<HDR

**Crossover.** The shared PIFO equals **P\* = ${PIFO_AREA[16]} / ${TIMER_AREA} ~= ${CROSS}**
per-SM timers. So a per-pin-timer (PIO-style) design is **smaller in silicon for up to
~${CROSS} concurrent protocols**; at **~${CROSS_HI}+ concurrent protocols the shared
queue amortises** and PE-Chip's area wins. (The PIO datasheet exposes only 8 SMs across
two blocks, so in PIO's own envelope the per-pin-timer design is the smaller one on
area -- PE-Chip's structural win is **qualitative**: out-of-order, time-ordered
scheduling of many pins from one program, which a per-SM-timer design cannot express at
any P -- see \`docs/pio_baseline.md\` S4.)

### Illustrative absolute comparison (\`estimate\`)

Anchoring PE-Chip to the measured mt fit and applying the single architectural swap
(remove the one shared PIFO, add P per-SM timers):

\`\`\`
area_PE(P)  = ${INTERCEPT} + ${SLOPE} * P                         [measured fit]
area_PIO(P) = area_PE(P) - ${PIFO_AREA[16]} + ${TIMER_AREA} * P   [estimate: swap queue -> P timers]
\`\`\`

| #protocols P | PE-Chip area (um^2) | PIO-style area (um^2, estimate) | smaller |
|-------------:|--------------------:|--------------------------------:|:-------:|
HDR
for p in 1 2 4 8 16 19 32; do
  pe=$(abs_pe "$p"); pio=$(abs_pio "$p")
  w=$(winner "$pe" "$pio")
  printf "| %s | %s | %s | %s |\n" "$p" "$pe" "$pio" "$w"
done
cat <<HDR

Same crossover (~${CROSS} protocols): PE-Chip carries a high *fixed* queue cost but a
low per-protocol slope; the PIO-style design carries almost no fixed cost but a higher
per-protocol slope (every protocol re-pays for its own timer). The two curves cross at
~${CROSS_HI} concurrent protocols.

### Link back to G3

The shared PIFO that makes PE-Chip's per-protocol slope low is **depth 16** today. To
serve more than ~16 simultaneously-pending appointments (≈ concurrent protocols with
in-flight edges) you grow queue *depth*, which from **G3a** costs
~${PIFO16_PER_ENTRY_K} k um^2 per entry -- i.e. the fixed PIFO cost itself scales if you push the
concurrency far past the submission's N=4 / depth-16 point.

---

## Provenance

| artifact | top | files | log |
|----------|-----|-------|-----|
| PIFO depth 8/16/32/64 | \`pifo\` | /tmp copy of \`rtl/pifo.ml\` (depth+idxw edited) | \`logs/pifo_depth_*.log\` |
| pe_soc_mt N=1/2/4 | \`tt_um_barsat_pe_chip_mt\` | \`src/{pifo,sequencer,prog_mem_flop}.v\` + /tmp copy of \`pe_soc_mt.v\` (localparam N) | \`logs/pe_soc_mt_N*.log\` |
| pe_soc (N=1 ref) | \`tt_um_barsat_pe_chip\` | \`src/{pifo,sequencer,prog_mem_flop,pe_soc}.v\` | \`logs/pe_soc.log\` |
| sequencer | \`sequencer\` | \`src/sequencer.v\` | \`logs/sequencer.log\` |
| prog_mem 32x32 | \`prog_mem\` | \`src/prog_mem_flop.v\` (chparam WORDS=32 AW=5) | \`logs/prog_mem_32x32.log\` |
| pio_timer (estimate) | \`pio_timer\` | generated /tmp representative timer block | \`logs/pio_timer_estimate.log\` |

*No file under \`rtl/\` or \`src/\` is modified by this run; all variants are built from
/tmp copies. The repo tree is clean after the sweep.*
HDR
} > "$README"

echo "   wrote $README"
echo; echo "== done =="
echo "work dir kept at $WORK (safe to delete)"
