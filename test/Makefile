# Makefile
# See https://docs.cocotb.org/en/stable/quickstart.html for more info

# defaults
SIM ?= icarus
FST ?= -fst # Use more efficient FST format
TOPLEVEL_LANG ?= verilog
SRC_DIR = $(PWD)/../src
# Submission top is the SRAM-backed bigmem transceiver tt_um_barsat_pe_chip_mt_hs_rx_bm.
PROJECT_SOURCES = pe_soc_mt_hs_rx_bigmem.v sequencer_bm.v pifo_headsort_rx.v prog_mem_flop.v

ifneq ($(GATES),yes)

# RTL simulation:
SIM_BUILD				= sim_build/rtl
VERILOG_SOURCES += $(addprefix $(SRC_DIR)/,$(PROJECT_SOURCES))

else

# Gate level simulation:
SIM_BUILD				= sim_build/gl
COMPILE_ARGS    += -DGL_TEST
COMPILE_ARGS    += -DFUNCTIONAL
COMPILE_ARGS    += -DSIM
# The sg13cmos5l_dfrbpq cells (near the top of sg13cmos5l_stdcell.v) instantiate the
# ihp_dff_r UDP, which is defined near the BOTTOM of the same file. CI's iverilog build
# rejects that forward reference ("Unknown module type: ihp_dff_r"). Read a committed
# copy of the UDP primitives FIRST (test/ihp_udp_prims.v) so they are defined before use;
# the models' own `ifdef _udp_def_* include-guards then make stdcell.v skip re-defining
# them. (Committed, not generated, so it survives cocotb's sim_build cleaning.)
VERILOG_SOURCES += $(PWD)/ihp_udp_prims.v
VERILOG_SOURCES += $(PDK_ROOT)/ihp-sg13cmos5l/libs.ref/sg13cmos5l_io/verilog/sg13cmos5l_io.v
VERILOG_SOURCES += $(PDK_ROOT)/ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/verilog/sg13cmos5l_stdcell.v

# this gets copied in by the GDS action workflow
VERILOG_SOURCES += $(PWD)/gate_level_netlist.v

endif

# Behavioural model of the thread-0 SRAM hard macro (RM_IHPSG13_1P_256x32_c2_bm_bist):
# resolves the macro instance for BOTH RTL sim (bm top instantiates it) and GL sim (the
# netlist carries it as a blackbox). Registered 1-cycle read, bit-masked write -- matches
# the real macro's A_REN/A_DOUT timing. Committed so it survives sim_build cleaning.
VERILOG_SOURCES += $(PWD)/sram256_behav_sim.v

# Allow sharing configuration between design and testbench via `include`:
COMPILE_ARGS 		+= -I$(SRC_DIR)

# Include the testbench sources:
VERILOG_SOURCES += $(PWD)/tb.v
TOPLEVEL = tb

# List test modules to run, separated by commas and without the .py suffix:
COCOTB_TEST_MODULES = test

# include cocotb's make rules to take care of the simulator setup
include $(shell cocotb-config --makefiles)/Makefile.sim
