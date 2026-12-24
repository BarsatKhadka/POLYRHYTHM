read_liberty /Users/barsat/pdk-ihp/ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/lib/sg13cmos5l_stdcell_slow_1p08V_125C.lib
read_verilog fire_apply_ma_mapped.v
link_design fire_apply_ma
set_max_delay -from [all_inputs] -to [all_outputs] 100
report_checks -unconstrained -path_delay max -digits 3
