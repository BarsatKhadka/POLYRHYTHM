# E11 -- third-party bus-model oracle (cocotbext-uart / cocotbext-spi).
#
# Checks the chip's protocol OUTPUT with an independently-written decoder package
# as a second oracle. The DUT is instantiated directly (TOPLEVEL below) and is
# NOT modified.
#
# Run (from the repo root):
#   source local-flow/env.sh
#   export PATH=/Users/barsat/PE-Chip/_opam/bin:$PATH
#   make -C test/cocotbext
#
# cocotb + the cocotbext-* decoders are installed in the local-flow venv that
# `env.sh` puts on PATH, so `cocotb-config` resolves from that command. (They
# are ALSO installed in the `pip3 install --user` site for Python 3.9; if you
# run without env.sh, prepend  PATH=$(python3 -m site --user-base)/bin:$PATH  so
# cocotb-config is found. Keep ONE cocotb on PATH -- do not mix the two.)
# iverilog comes from the local-flow env (or Homebrew).

SIM ?= icarus
TOPLEVEL_LANG ?= verilog

# Thin wrapper (tb.v) that instantiates the UNMODIFIED SoC and mirrors the
# protocol output bits to SCALAR nets. This is required purely because Icarus
# cannot place an edge callback on a vector bit-select (uo_out[0]), which is
# what cocotbext-uart's FallingEdge() start-bit sync needs. The DUT file
# (src/pe_soc.v) is not changed; tb.v only taps its outputs.
TOPLEVEL = tb

# cocotb test module
COCOTB_TEST_MODULES = test_oracles
MODULE             ?= test_oracles   # alias for older cocotb versions

SRC_DIR = $(CURDIR)/../../src
PROJECT_SOURCES = pe_soc.v sequencer.v pifo.v prog_mem_flop.v
VERILOG_SOURCES += $(addprefix $(SRC_DIR)/,$(PROJECT_SOURCES))
VERILOG_SOURCES += $(CURDIR)/tb.v

# allow `include` of config headers in src/
COMPILE_ARGS += -I$(SRC_DIR)

include $(shell cocotb-config --makefiles)/Makefile.sim
