# Makefile
# See https://docs.cocotb.org/en/stable/quickstart.html for more info

# defaults
SIM ?= icarus
FST ?= -fst # Use more efficient FST format
TOPLEVEL_LANG ?= verilog
SRC_DIR = $(PWD)/../src
PROJECT_SOURCES = pe_soc.v sequencer.v pifo.v prog_mem_flop.v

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
# rejects that forward reference ("Unknown module type: ihp_dff_r"). Extract the UDP
# primitive block and read it FIRST so the primitives are defined before use; the
# file's own `ifdef _udp_def_* include-guards then make stdcell.v skip re-defining them.
STDCELL_V = $(PDK_ROOT)/ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/verilog/sg13cmos5l_stdcell.v
IHP_UDP_PRIMS = $(SIM_BUILD)/ihp_udp_prims.v
$(shell mkdir -p $(SIM_BUILD); awk '/`ifdef _udp_def_/{p=1} p' $(STDCELL_V) > $(IHP_UDP_PRIMS))
VERILOG_SOURCES += $(IHP_UDP_PRIMS)
VERILOG_SOURCES += $(PDK_ROOT)/ihp-sg13cmos5l/libs.ref/sg13cmos5l_io/verilog/sg13cmos5l_io.v
VERILOG_SOURCES += $(STDCELL_V)

# this gets copied in by the GDS action workflow
VERILOG_SOURCES += $(PWD)/gate_level_netlist.v

endif

# Allow sharing configuration between design and testbench via `include`:
COMPILE_ARGS 		+= -I$(SRC_DIR)

# Include the testbench sources:
VERILOG_SOURCES += $(PWD)/tb.v
TOPLEVEL = tb

# List test modules to run, separated by commas and without the .py suffix:
COCOTB_TEST_MODULES = test

# include cocotb's make rules to take care of the simulator setup
include $(shell cocotb-config --makefiles)/Makefile.sim
