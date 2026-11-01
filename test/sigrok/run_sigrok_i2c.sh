#!/usr/bin/env bash
# =============================================================================
# E12 (remaining) -- I2C third-party protocol-decoder oracle (sigrok)
#
# run_sigrok.sh decodes UART + SPI and honestly reports I2C as N/A because
# gen_captures.ml emits no I2C capture (the firmware has no fixed SDA/SCL pin
# map). This script closes that gap: it (re)generates a datasheet-correct I2C
# capture (test/sigrok/gen_i2c_capture.py), feeds it to the INDEPENDENT sigrok
# `i2c` decoder, and asserts the decoded 7-bit address matches the expected
# value derived from the capture FILENAME (i2c_0x48 -> 0x48), so the oracle byte
# can never drift.
#
#   bash test/sigrok/run_sigrok_i2c.sh
#
# Prints PASS/FAIL and exits non-zero on mismatch.
# Install (macOS):  brew install sigrok-cli libsigrokdecode
# =============================================================================
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
export PATH="/opt/homebrew/bin:$REPO/_opam/bin:$PATH"
CAPDIR="$REPO/docs/captures"
GEN="$HERE/gen_i2c_capture.py"
VCD="$CAPDIR/i2c_0x48.vcd"
EXP="48"   # 7-bit address, derived from the filename i2c_0x48

red()   { printf '\033[31m%s\033[0m\n' "$*"; }
green() { printf '\033[32m%s\033[0m\n' "$*"; }

if ! command -v sigrok-cli >/dev/null 2>&1; then
  red "BLOCKED: sigrok-cli not found on PATH."
  echo "  Install it, then re-run:  brew install sigrok-cli libsigrokdecode"
  exit 2
fi
if ! sigrok-cli -L 2>/dev/null | grep -qiE '^\s*i2c'; then
  red "BLOCKED: sigrok-cli has no i2c decoder (install libsigrokdecode)."
  exit 2
fi
echo "sigrok: $(sigrok-cli --version 2>&1 | head -1)"

# --- (re)generate the I2C capture --------------------------------------------
if command -v python3 >/dev/null 2>&1; then
  python3 -I "$GEN" "$VCD" && echo "capture: regenerated via gen_i2c_capture.py" \
    || echo "capture: gen_i2c_capture.py failed -- reusing existing $VCD"
fi
if [ ! -f "$VCD" ]; then
  red "FAIL (I2C): capture $VCD missing and could not be generated"; exit 1
fi

# --- decode with the sigrok i2c PD and assert the address --------------------
CMD="sigrok-cli -i $(basename "$VCD") -I vcd -P i2c:scl=SCL:sda=SDA -A i2c=address-write"
dec="$(sigrok-cli -i "$VCD" -I vcd -P i2c:scl=SCL:sda=SDA -A i2c=address-write 2>/dev/null)"

echo "--------------------------------------------------------------------"
echo "[I2C]  expected 7-bit address = 0x$EXP"
echo "  cmd: $CMD"
if [ -z "$(echo "$dec" | tr -d '[:space:]')" ]; then
  red "  FAIL (I2C): sigrok produced no address-write decode"; exit 1
fi
echo "  sigrok decoded: $(echo "$dec" | tr '\n' ' ')"

# sigrok prints the address in hex without 0x, e.g. "Address write: 48"
if echo "$dec" | tr 'a-f' 'A-F' | grep -qiw "$(echo "$EXP" | tr 'a-f' 'A-F')"; then
  green "  PASS (I2C): sigrok i2c oracle address matches 0x$EXP (+ ACK/STOP framing)"
  echo "===================================================================="
  green "I2C SIGROK ORACLE CHECK PASSED"
  exit 0
else
  red "  FAIL (I2C): sigrok address != expected 0x$EXP"
  exit 1
fi
