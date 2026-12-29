# Automated Vivado xsim RTL simulation script for Lean Tiny Tapeout tt_um_nusantara_core
# Usage:
#   vivado -mode batch -nojournal -nolog -source tt/test/run_tt_rtl_sim.tcl

set script_dir [file dirname [file normalize [info script]]]
set tt_dir     [file normalize [file join $script_dir ..]]
set repo_root  [file normalize [file join $tt_dir ..]]
set src_dir    [file join $tt_dir src]
set build_dir  [file join $repo_root build tt_sim]
file mkdir $build_dir

set rtl_files [list \
    [file join $src_dir tt_regfile_e.v] \
    [file join $src_dir tt_core_rv32em.v] \
    [file join $src_dir tt_qspi_ctrl.v] \
    [file join $src_dir tt_um_nusantara_core.v] \
]

set tb_files [list \
    [file join $script_dir qspi_mem_model.v] \
    [file join $script_dir tb_tt_um_nusantara_core.v] \
]

set xsim_cmd_file [file join $build_dir xsim_run.tcl]
set fp [open $xsim_cmd_file w]
puts $fp "run all"
puts $fp "quit"
close $fp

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

cd $repo_root

set xvlog_log [file join $build_dir xvlog.log]
set xelab_log [file join $build_dir xelab.log]
set xsim_log  [file join $build_dir xsim.log]

puts "=== \[TT-SIM\] Running xvlog ==="
set xvlog_cmd [concat [list $xvlog_exe --work work -i $src_dir --log $xvlog_log] $rtl_files $tb_files]
if {[catch {exec {*}$xvlog_cmd >@stdout 2>@stderr} err]} {
    puts "ERROR: xvlog failed: $err"
    exit 1
}

puts "=== \[TT-SIM\] Running xelab ==="
set xelab_cmd [list $xelab_exe --debug typical --snapshot tb_tt_um_sim --log $xelab_log work.tb_tt_um_nusantara_core]
if {[catch {exec {*}$xelab_cmd >@stdout 2>@stderr} err]} {
    puts "ERROR: xelab failed: $err"
    exit 1
}

puts "=== \[TT-SIM\] Running xsim ==="
set xsim_cmd [list $xsim_exe tb_tt_um_sim -tclbatch $xsim_cmd_file --log $xsim_log]
if {[catch {exec {*}$xsim_cmd >@stdout 2>@stderr} err]} {
    puts "ERROR: xsim failed: $err"
    exit 1
}

set fp [open $xsim_log r]
set log_text [read $fp]
close $fp

if {[string first "TESTBENCH_PASS" $log_text] >= 0 && [string first "TESTBENCH_FAIL" $log_text] < 0} {
    puts "=== \[TT-SIM\] PASSED ==="
    exit 0
} else {
    puts "=== \[TT-SIM\] FAILED (see $xsim_log) ==="
    exit 1
}
