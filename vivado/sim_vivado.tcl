#-----------------------------------------------------------------------------
# sim_vivado.tcl - run the testbenches in the Vivado simulator (xsim)
#
# The same testbenches run in Icarus (scripts/run_all.sh). The ring oscillators
# are the behavioural model (rtl/sim/ro_env.v, define SIM_RO_MODEL), because
# a real combinational loop cannot be simulated meaningfully.
#
# Batch (Windows: "Vivado 2023.x Tcl Shell" or cmd; Linux: shell), from the
# project root:
#   vivado -mode batch -source vivado/sim_vivado.tcl -tclargs quick
#   vivado -mode batch -source vivado/sim_vivado.tcl -tclargs all
#   vivado -mode batch -source vivado/sim_vivado.tcl -tclargs tb_trng_cap tb_puf_spi
# GUI with waveforms (one testbench, simulation stays open):
#   vivado -mode gui   -source vivado/sim_vivado.tcl -tclargs gui tb_trng_cap
# Inside an open Vivado (Tcl Console):
#   set argv {quick}; source C:/path/to/puf_sec_chip/vivado/sim_vivado.tcl
#
#   quick = 5 unit/block tests (about 5-15 min)
#   all   = quick + full system (2 chips, every command and attack) + 8-chip
#           PUF statistics (each of the last two can take 15-40 min in xsim)
# Result: build/vivado_sim/summary.txt (PASS/FAIL per testbench) and the
# simulate.log of each run copied to build/vivado_sim/logs/.
#-----------------------------------------------------------------------------
set root [file normalize [file join [file dirname [info script]] ..]]
set out  [file join $root build vivado_sim]
file mkdir [file join $out logs]

set quick {tb_ham1511 tb_bch255 tb_ro_meas tb_trng_health tb_trng_cap tb_puf_spi}
set slow  {tb_puf_system tb_puf_stats}

if {![info exists argv]} { set argv {} }
set gui 0
set tests {}
foreach a $argv {
    switch -- $a {
        quick   { set tests [concat $tests $quick] }
        all     { set tests [concat $tests $quick $slow] }
        gui     { set gui 1 }
        default { lappend tests $a }
    }
}
if {[llength $tests] == 0} { set tests $quick }

# ---------------------------------------------------------------- project
create_project puf_sim [file join $out proj] -part xc7z020clg400-1 -force
set_property target_language Verilog [current_project]
set rtl [glob [file join $root rtl *.v]]
lappend rtl [file join $root rtl sim ro_env.v]
set tbs [glob [file join $root tb *.v]]
add_files -fileset sim_1 -norecurse [concat $rtl $tbs]
set_property verilog_define {SIM_RO_MODEL} [get_filesets sim_1]
set_property source_mgmt_mode None [current_project]
if {!$gui} {
    set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets sim_1]
} else {
    set_property -name {xsim.simulate.runtime} -value {0ns} -objects [get_filesets sim_1]
    set_property -name {xsim.simulate.log_all_signals} -value {true} -objects [get_filesets sim_1]
}
set simdir [file join $out proj puf_sim.sim sim_1 behav xsim]

proc grab {simdir out tb} {
    set log [file join $simdir simulate.log]
    set res "NO RESULT"
    if {[file exists $log]} {
        file copy -force $log [file join $out logs ${tb}.log]
        set f [open $log r]; set txt [read $f]; close $f
        if {[regexp {RESULT: PASS} $txt]} { set res PASS } elseif {[regexp {RESULT: FAIL} $txt]} { set res FAIL }
        # last 'checks'/'PASS n of m' style summary line, if the testbench prints one
        set lines [split $txt "\n"]
        foreach l $lines { if {[regexp -nocase {(checks:|passed|errors:)} $l]} { set last $l } }
        if {[info exists last]} { append res "   ([string trim $last])" }
    }
    # data files written by the testbenches (xsim runs inside $simdir)
    foreach f {transcript.txt puf_char.csv} {
        if {[file exists [file join $simdir $f]]} {
            file copy -force [file join $simdir $f] [file join $out $f]
        }
    }
    return $res
}

if {$gui} {
    set tb [lindex $tests 0]
    set_property top $tb [get_filesets sim_1]
    set_property top_lib xil_defaultlib [get_filesets sim_1]
    launch_simulation -simset sim_1 -mode behavioral
    puts "Simulation of $tb is open. Add signals to the wave window, then e.g.:  run 200 us   or   run all"
    return
}

set summary {}
foreach tb $tests {
    puts "================ $tb"
    set_property top $tb [get_filesets sim_1]
    set_property top_lib xil_defaultlib [get_filesets sim_1]
    set t0 [clock seconds]
    # tb_bch255 reads its vectors from an absolute path (xsim runs in its own folder);
    # make them first with:  python3 scripts/ecc/gen_vec.py quick
    set more {}
    if {$tb eq "tb_bch255"} { set more "-testplusarg VEC=[file join $root build bch255_vec.txt]" }
    set_property -name {xsim.simulate.xsim.more_options} -value $more -objects [get_filesets sim_1]
    if {[catch {launch_simulation -simset sim_1 -mode behavioral} msg]} {
        puts "launch_simulation failed for $tb: $msg"
    }
    catch {close_sim -force -quiet}
    set res [grab $simdir $out $tb]
    set dt [expr {[clock seconds] - $t0}]
    lappend summary [format "%-16s %s   [%d s]" $tb $res $dt]
    puts "$tb -> $res"
}

set f [open [file join $out summary.txt] w]
puts "\n======== Vivado simulator summary"
foreach l $summary { puts $l; puts $f $l }
close $f
set nfail 0
foreach l $summary { if {![string match "*PASS*" $l]} { incr nfail } }
if {$nfail == 0} { puts "ALL VIVADO SIMULATIONS PASSED" } else { puts "$nfail TESTBENCH(ES) DID NOT PASS - see build/vivado_sim/logs/" }
if {[file exists [file join $out transcript.txt]]} {
    puts "Optional cross-check of the crypto results against the Python Ascon reference:"
    puts "  python scripts/check_transcript.py build/vivado_sim/transcript.txt"
}
if {[file exists [file join $out puf_char.csv]]} {
    puts "PUF statistics of the 8 simulated chips:"
    puts "  python scripts/puf_stats.py build/vivado_sim/puf_char.csv 0.44"
}
close_project
