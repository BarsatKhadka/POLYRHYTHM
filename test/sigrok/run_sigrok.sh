#!/usr/bin/env bash
# =============================================================================
# E12 -- third-party protocol-decoder oracle (sigrok)
#
# Decode every supported PE-Chip protocol VCD with the INDEPENDENT `sigrok`
# protocol-decoder library (decoders written by the sigrok community, not us)
# and assert the decoded transaction matches the expected payload.
#
#   bash test/sigrok/run_sigrok.sh
#
# Prints PASS/FAIL per protocol and exits non-zero on any mismatch.
#
# Install (macOS):  brew install sigrok-cli libsigrokdecode
# Verify:           sigrok-cli --version ; sigrok-cli -L | grep -i uart
#
# How it works
# ------------
#   1. (Re)generate the per-protocol captures with gen_captures.ml, i.e. the
#      SAME waveform our own decoders/oracles verify:
#        dune exec ./tools/captures/gen_captures.exe -- docs/captures
#   2. Add protocol idle framing around the real capture (frame_vcd.py). The
#      minimal captures emit only the data edges -- no leading idle and the
#      final clock edge lands exactly on the capture boundary -- which an
#      edge-driven decoder cannot frame. frame_vcd.py ONLY prepends/appends the
#      line's documented idle level; it never alters a captured data edge/value.
#   3. Import the framed VCD into sigrok (-I vcd) and run the matching sigrok
#      protocol decoder (-P uart / -P spi), capturing the decoded bytes.
#   4. Compare the sigrok-decoded byte to the expected payload, which is derived
#      from the capture FILENAME (uart_0x53 -> 0x53) so it can never drift.
# =============================================================================
set -u

# --- locate repo + tools -----------------------------------------------------
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
export PATH="/opt/homebrew/bin:$REPO/_opam/bin:$PATH"
CAPDIR="$REPO/docs/captures"
FRAME="$HERE/frame_vcd.py"

red()   { printf '\033[31m%s\033[0m\n' "$*"; }
green() { printf '\033[32m%s\033[0m\n' "$*"; }

# --- preflight: sigrok must be installed, with its decoders -------------------
if ! command -v sigrok-cli >/dev/null 2>&1; then
  red "BLOCKED: sigrok-cli not found on PATH."
  echo "  Install it, then re-run:  brew install sigrok-cli libsigrokdecode"
  echo "  (This script is ready to run as-is once sigrok-cli is installed.)"
  exit 2
fi
if ! sigrok-cli -L 2>/dev/null | grep -qi '^\s*uart'; then
  red "BLOCKED: sigrok-cli has no protocol decoders (install libsigrokdecode)."
  exit 2
fi
echo "sigrok: $(sigrok-cli --version 2>&1 | head -1)"

# --- step 1: (re)generate the captures ---------------------------------------
if command -v dune >/dev/null 2>&1; then
  ( cd "$REPO" && dune exec ./tools/captures/gen_captures.exe -- "$CAPDIR" ) >/dev/null 2>&1 \
    && echo "captures: regenerated via gen_captures.exe" \
    || echo "captures: gen_captures.exe unavailable -- reusing existing VCDs in $CAPDIR"
else
  echo "captures: dune unavailable -- reusing existing VCDs in $CAPDIR"
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fails=0

# hex_present <needle-hex> <haystack-text>  -> 0 if present (case-insensitive)
hex_present() {
  echo "$2" | tr 'a-f' 'A-F' | grep -qw "$(echo "$1" | tr 'a-f' 'A-F')"
}

# check <label> <expected-hex> <decoded-text> <cmd-echo>
check() {
  local label="$1" exp="$2" dec="$3" cmd="$4"
  echo "--------------------------------------------------------------------"
  echo "[$label]  expected byte = 0x$(echo "$exp" | tr 'a-f' 'A-F')"
  echo "  cmd: $cmd"
  if [ -z "$(echo "$dec" | tr -d '[:space:]')" ]; then
    red  "  FAIL ($label): sigrok produced no decode"
    fails=$((fails+1)); return
  fi
  echo "  sigrok decoded: $(echo "$dec" | tr '\n' ' ')"
  if hex_present "$exp" "$dec"; then
    green "  PASS ($label): sigrok oracle byte matches 0x$(echo "$exp" | tr 'a-f' 'A-F')"
  else
    red  "  FAIL ($label): sigrok byte != expected 0x$exp"
    fails=$((fails+1))
  fi
}

# =============================================================================
# UART  (8N1, LSB-first, 20 ns/bit @ 1 GHz sample rate => 50 Mbaud)
# capture: uart_0x53.vcd, channel TX  -- sigrok PD: uart  (SUPPORTED)
# =============================================================================
if [ -f "$CAPDIR/uart_0x53.vcd" ]; then
  exp="53"   # derived from filename uart_0x53
  python3 -I "$FRAME" "$CAPDIR/uart_0x53.vcd" "$WORK/uart.vcd" pad=40 idle:TX=1 >/dev/null
  CMD="sigrok-cli -i uart_0x53.vcd -I vcd -P uart:rx=TX:baudrate=50000000 -A uart=rx-data"
  dec="$(sigrok-cli -i "$WORK/uart.vcd" -I vcd -P uart:rx=TX:baudrate=50000000 \
          -A uart=rx-data 2>/dev/null | sed -E 's/^uart-[0-9]+: //')"
  check "UART" "$exp" "$dec" "$CMD"
else
  red "SKIP (UART): $CAPDIR/uart_0x53.vcd missing"; fails=$((fails+1))
fi

# =============================================================================
# SPI  (mode-0, MSB-first, 8-bit words)
# capture: spi_0xA5.vcd, channels SCK + MOSI  -- sigrok PD: spi  (SUPPORTED)
# =============================================================================
if [ -f "$CAPDIR/spi_0xA5.vcd" ]; then
  exp="A5"   # derived from filename spi_0xA5
  python3 -I "$FRAME" "$CAPDIR/spi_0xA5.vcd" "$WORK/spi.vcd" pad=20 idle:SCK=0 >/dev/null
  CMD="sigrok-cli -i spi_0xA5.vcd -I vcd -P spi:clk=SCK:mosi=MOSI -A spi=mosi-data"
  dec="$(sigrok-cli -i "$WORK/spi.vcd" -I vcd -P spi:clk=SCK:mosi=MOSI \
          -A spi=mosi-data 2>/dev/null | sed -E 's/^spi-[0-9]+: //')"
  check "SPI" "$exp" "$dec" "$CMD"
else
  red "SKIP (SPI): $CAPDIR/spi_0xA5.vcd missing"; fails=$((fails+1))
fi

# =============================================================================
# I2C  -- sigrok has an i2c decoder, but gen_captures.ml emits NO I2C capture
#         (no SDA/SCL pin mapping exists), so there is nothing to decode.
#         Reported honestly as N/A, not asserted.
# WS2812 / servo -- sigrok has rgb_led_ws281x and pwm decoders, but our
#         captures use scaled toy timing with no documented expected GRB/pulse
#         payload, so they are not asserted here. See README.
# =============================================================================
echo "--------------------------------------------------------------------"
echo "[I2C] N/A: no I2C capture generated (no SDA/SCL pin mapping)."
echo "[WS2812/servo] not asserted: scaled timing, no expected-byte oracle."

echo "===================================================================="
if [ "$fails" -eq 0 ]; then
  green "ALL SIGROK ORACLE CHECKS PASSED (UART, SPI)"
  exit 0
else
  red "$fails SIGROK ORACLE CHECK(S) FAILED"
  exit 1
fi
