# Automated Vivado Synthesis Script for NusantaraCORE SoC
# Target: Digilent Zybo Z7-10 (xc7z010clg400-1) @ 50 MHz
# Usage:
#   vivado -mode batch -source scripts/run_vivado_synth.tcl

set script_dir [file dirname [file normalize [info script]]]
set repo_root  [file normalize [file join $script_dir ..]]
set rtl_dir    [file join $repo_root rtl]
set xdc_file   [file join $repo_root constraints zybo_z7_10.xdc]
set hex_file   [file join $repo_root tb test_prog.hex]
set out_dir    [file join $repo_root build synth]

file mkdir $out_dir
cd $repo_root

set part "xc7z010clg400-1"
set top  "nusantara_soc"

puts "=== \[SYNTH\] Target Part : $part ==="
puts "=== \[SYNTH\] Top Module  : $top ==="
puts "=== \[SYNTH\] Firmware Hex: $hex_file ==="

# Read RTL sources (Verilog-2001)
set rtl_files [list \
    [file join $rtl_dir regfile.v] \
    [file join $rtl_dir if_stage.v] \
    [file join $rtl_dir id_stage.v] \
    [file join $rtl_dir alu.v] \
    [file join $rtl_dir mdu.v] \
    [file join $rtl_dir lsu.v] \
    [file join $rtl_dir csr_unit.v] \
    [file join $rtl_dir imem_sram.v] \
    [file join $rtl_dir dmem_sram.v] \
    [file join $rtl_dir analog_afe_stub.v] \
    [file join $rtl_dir nusantara_core.v] \
    [file join $rtl_dir nusantara_soc.v] \
]

foreach f $rtl_files {
    read_verilog $f
}

# Read Zybo Z7-10 constraints
read_xdc $xdc_file

# Run synthesis with initialized IMEM so core logic is preserved accurately
synth_design \
    -top $top \
    -part $part \
    -include_dirs [list $rtl_dir] \
    -generic IMEM_DEPTH=4096 \
    -generic DMEM_DEPTH=4096 \
    -generic INIT_FILE="tb/test_prog.hex"

# Save post-synthesis checkpoint
write_checkpoint -force [file join $out_dir "${top}_post_synth.dcp"]

# Generate full verification reports
report_utilization -file [file join $out_dir utilization.rpt]
report_utilization -hierarchical -file [file join $out_dir utilization_hier.rpt]
report_timing_summary -delay_type min_max -report_unconstrained -check_timing_verbose -max_paths 10 -input_pins -file [file join $out_dir timing_summary.rpt]
report_timing -max_paths 5 -sort_by slack -path_type full -file [file join $out_dir timing_top5.rpt]
report_drc -file [file join $out_dir drc.rpt]
report_methodology -file [file join $out_dir methodology.rpt]
check_timing -verbose -file [file join $out_dir check_timing.rpt]

# Programmatic latch check
set latch_cells [get_cells -quiet -hier -filter {IS_PRIMITIVE && REF_NAME =~ "LD*"}]
set latch_count [llength $latch_cells]

# Extract timing summary metrics
set wns "N/A"
set tns "N/A"
set whs "N/A"
set timing_paths [get_timing_paths -quiet -max_paths 1 -setup]
if {[llength $timing_paths] > 0} {
    set wns [get_property SLACK [lindex $timing_paths 0]]
}
set hold_paths [get_timing_paths -quiet -max_paths 1 -hold]
if {[llength $hold_paths] > 0} {
    set whs [get_property SLACK [lindex $hold_paths 0]]
}

puts "============================================================"
puts "  NusantaraCORE Post-Synthesis Summary ($part)"
puts "  Inferred Latches : $latch_count"
puts "  Setup WNS (ns)   : $wns"
puts "  Hold  WHS (ns)   : $whs"
if {$wns ne "N/A" && [expr {20.0 - $wns}] > 0.0} {
    set fmax [expr {1000.0 / (20.0 - $wns)}]
    puts [format "  Est. Fmax (MHz)  : %.2f" $fmax]
}
puts "  Reports written to: $out_dir"
puts "============================================================"

if {$latch_count > 0} {
    puts "ERROR: Inferred latches detected: $latch_cells"
    exit 1
}

puts "=== \[SYNTH\] COMPLETE ==="
exit 0
