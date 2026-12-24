read_liberty /Users/barsat/pdk-ihp/ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/lib/sg13cmos5l_stdcell_slow_1p08V_125C.lib
read_verilog fire_apply_ma_mapped.v
link_design fire_apply_ma
create_clock -name vclk -period 20 [list]
set_max_delay -from [all_inputs] -to [all_outputs] 20
set_input_delay 0 -clock vclk [all_inputs]
set_output_delay 0 -clock vclk [all_outputs]
report_checks -path_delay max -unconstrained -fields {slew cap} -digits 3
