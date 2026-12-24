#!/usr/bin/env bash
# Full-width protocol loopback on the SRAM (512-word) program memory.
# Builds the full-width firmwares (SPI-16, Manchester-8, 16-bit clocked word --
# each >64 words, so they do NOT fit the flop prog mem), loads them into the
# SRAM-backed SoC (src/pe_soc.v + src/prog_mem_sram.v + the behavioural 512x32
# SRAM macro) and checks emit->loopback->recognise recovers the emitted value.
# Additive; nothing under src/ lib/ rtl/ is modified.
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
export PATH="$PWD/_opam/bin:$PATH"
GEN=/tmp/sram_fw; mkdir -p "$GEN"
IVL=$(command -v iverilog); VVP=$(command -v vvp)

echo "=== generate full-width firmwares (model self-checked) ==="
dune exec ./eval/sram_fullwidth/gen_fw.exe -- "$GEN" || exit 1

echo
echo "=== build SRAM-backed SoC (pe_soc.v + prog_mem_sram.v + behavioural 512x32 SRAM) ==="
$IVL -g2012 -DSIM -o /tmp/sram_lb.vvp \
  eval/sram_fullwidth/pe_soc_loopback_tb512.v \
  src/pe_soc.v src/sequencer.v src/pifo.v src/prog_mem_sram.v \
  eval/sram_fullwidth/sram_beh_512x32.v || { echo "BUILD FAIL"; exit 1; }
echo "  build OK"

echo
echo "=== run each full-width protocol (RTL, SRAM prog mem) ==="
pass=0; tot=0
while read -r name nwords nsamp exp; do
  [ -z "$name" ] && continue
  tot=$((tot+1))
  r=$($VVP /tmp/sram_lb.vvp +PROG=$GEN/$name.hex +NWORDS=$nwords +NSAMP=$nsamp \
        +EXP=$(printf '%x' "$exp") 2>&1 | grep TB_RESULT)
  if echo "$r" | grep -q PASS; then pass=$((pass+1)); st=PASS; else st=FAIL; fi
  printf "  %-18s words=%-3s nsamp=%-2s : %s\n" "$name" "$nwords" "$nsamp" "$st"
  echo "$r" | sed 's/^/      /'
done < "$GEN/manifest.txt"

echo
echo "=== SRAM full-width loopback: $pass/$tot PASS (RTL, 512-word SRAM program memory) ==="
[ "$pass" -eq "$tot" ] && echo "ALL full-width protocols recover on the SRAM program memory." || echo "SOME FAILED"
