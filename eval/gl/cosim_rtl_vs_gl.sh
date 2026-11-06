#!/usr/bin/env bash
# RTL-vs-netlist differential co-simulation: run each gate-level functional test on the
# RTL and on the signed-off netlist with identical stimulus; the verdicts must be
# bit-identical (conformance equivalence, the complement of the non-converging formal one).
set -u
ROOT=/Users/barsat/PE-Chip; cd "$ROOT"
SANE=eval/gl/build_routed/cmos5l_sane.v
NL=runs/wokwi/final/nl/tt_um_barsat_pe_chip_mt_hs_rx.nl.v
RTL="src/pe_soc_mt_hs_rx.v src/sequencer.v src/prog_mem_flop.v src/pifo_headsort_rx.v"
one () { # name tb "args"
  local n=$1 tb=$2; shift 2
  iverilog -g2012 -DSIM -o /tmp/${n}_r.vvp $tb $RTL 2>/dev/null
  iverilog -g2012 -DSIM -DFUNCTIONAL -gspecify -o /tmp/${n}_g.vvp $tb "$SANE" "$NL" 2>/dev/null
  local r g; r=$(vvp /tmp/${n}_r.vvp "$@" 2>/dev/null|grep TB_RESULT|head -1|grep -oE 'PASS|FAIL')
  g=$(vvp /tmp/${n}_g.vvp "$@" 2>/dev/null|grep TB_RESULT|head -1|grep -oE 'PASS|FAIL')
  [ -n "$r" ]&&[ "$r" = "$g" ]&&echo "  $n: IDENTICAL ($r)"||echo "  $n: DIFFER (RTL=$r GL=$g)"
}
one loopback eval/gl/tb/pe_mt_hs_rx_t3_loopback_gl_tb.v +PROG=/tmp/t3fw/dshot7_55.hex +NBITS=3 +THR=30 +EXP=5
one crc4 eval/gl/tb/pe_mt_hs_rx_t3_crc_gl_tb.v +PROG=/tmp/crcfw/crc_t3.hex +BIT=8 +EXP=6367 +MASK=FFFF
one crc8 eval/gl/tb/pe_mt_hs_rx_t3_crc_gl_tb.v +PROG=/tmp/crcfw/crc8_t3.hex +BIT=8 +EXP=7711 +MASK=1FFF
one fourrx eval/gl/tb/pe_mt_hs_rx_4rx_gl_tb.v +P0=/tmp/echofw/echo_pin0.hex +P1=/tmp/echofw/echo_pin1.hex +P4=/tmp/echofw/echo_pin4.hex +P5=/tmp/echofw/echo_pin5.hex
