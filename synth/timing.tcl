# Invoke with sta -no_init -exit <path-to-timing.tcl> from the mapped directory.
read_liberty tech.lib
read_verilog sta.v
link_design fp_dot2
create_clock -name core -period 10.0 [get_ports clk]
set data_in [get_ports {rst_n in_valid fmt_bf16 a* b* c[*] d*}]
if {[llength $data_in] != 67} {error "Expected 67 non-clock input pins"}
set_input_delay -clock core 0.0 $data_in
set_input_transition 0.05 $data_in
set_output_delay -clock core 0.0 [all_outputs]
set_load 5.0 [all_outputs]
check_setup
report_checks -path_delay max -digits 4
