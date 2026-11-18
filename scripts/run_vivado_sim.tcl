# Automated Vivado xsim simulation script for NusantaraCORE SoC
# Usage:
#   vivado -mode batch -source scripts/run_vivado_sim.tcl
# Or run xvlog/xelab/xsim directly from repo root.

set script_dir [file dirname [file normalize [info script]]]
set repo_root  [file normalize [file join $script_dir ..]]
set build_dir  [file join $repo_root build sim]
file mkdir $build_dir

set rtl_dir [file join $repo_root rtl]
set tb_file [file join $repo_root tb tb_nusantara_soc.v]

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

# Create standalone xsim run command script
set xsim_cmd_file [file join $build_dir xsim_run.tcl]
set fp [open $xsim_cmd_file w]
puts $fp "run all"
puts $fp "quit"
close $fp

# Resolve Vivado bin directory from current executable or environment
set vivado_bin ""
if {[info exists ::env(XILINX_VIVADO)] && [file isdirectory [file join $::env(XILINX_VIVADO) bin]]} {
    set vivado_bin [file join $::env(XILINX_VIVADO) bin]
} else {
    set vivado_bin [file dirname [info nameofexecutable]]
}

set ext ""
if {$::tcl_platform(platform) eq "windows"} {
    set ext ".bat"
}

set xvlog_exe [file join $vivado_bin "xvlog$ext"]
set xelab_exe [file join $vivado_bin "xelab$ext"]
set xsim_exe  [file join $vivado_bin "xsim$ext"]

puts "=== \[SIM\] Working directory: $repo_root ==="
cd $repo_root

set xvlog_log [file join $build_dir xvlog.log]
set xelab_log [file join $build_dir xelab.log]
set xsim_log  [file join $build_dir xsim.log]

puts "=== \[SIM\] Running xvlog ==="
set xvlog_cmd [concat [list $xvlog_exe --work work -i $rtl_dir --log $xvlog_log] $rtl_files [list $tb_file]]
if {[catch {exec {*}$xvlog_cmd >@stdout 2>@stderr} err]} {
    puts "ERROR: xvlog failed: $err"
    exit 1
}

puts "=== \[SIM\] Running xelab ==="
set xelab_cmd [list $xelab_exe --debug typical --snapshot tb_nusantara_soc_sim --log $xelab_log work.tb_nusantara_soc]
if {[catch {exec {*}$xelab_cmd >@stdout 2>@stderr} err]} {
    puts "ERROR: xelab failed: $err"
    exit 1
}

puts "=== \[SIM\] Running xsim ==="
set xsim_cmd [list $xsim_exe tb_nusantara_soc_sim -tclbatch $xsim_cmd_file --log $xsim_log]
if {[catch {exec {*}$xsim_cmd >@stdout 2>@stderr} err]} {
    puts "ERROR: xsim failed: $err"
    exit 1
}

# Verify TESTBENCH_PASS in xsim log
set fp [open $xsim_log r]
set log_text [read $fp]
close $fp

if {[string first "TESTBENCH_PASS" $log_text] >= 0 && [string first "TESTBENCH_FAIL" $log_text] < 0} {
    puts "=== \[SIM\] PASSED ==="
    exit 0
} else {
    puts "=== \[SIM\] FAILED (see $xsim_log) ==="
    exit 1
}
