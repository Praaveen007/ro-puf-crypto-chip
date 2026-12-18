# -----------------------------------------------------------------------------
# build_pynq_z2.tcl
# PUF security chip prototype on PYNQ-Z2 (xc7z020clg400-1):
#   Zynq PS7 --M_AXI_GP0--> AXI interconnect --> puf_sec_axi (RTL module ref)
#   board pins: SW0 = factory pin, LD0..3 = key/tamper/debug/busy,
#               PMOD JA1..4 = SPI (SCK, MOSI, MISO, CS_N) for an external MCU
# Output: vivado/out/puf_sec.bit + puf_sec.hwh (+ utilization/timing/power,
#         ro_route_check.csv: every RO must be built and routed identically).
#
# usage (Vivado 2020.2 or newer), from this folder:
#   vivado -mode batch -source build_pynq_z2.tcl
#   vivado -mode batch -source build_pynq_z2.tcl -tclargs norloc   (if RLOC is rejected)
# -----------------------------------------------------------------------------
set norloc 0
if {[info exists argc] && $argc > 0 && [lindex $argv 0] eq "norloc"} { set norloc 1 }

set here [file dirname [file normalize [info script]]]
set root [file normalize "$here/.."]
set proj_dir "$here/proj"
set out_dir  "$here/out"

create_project puf_sec $proj_dir -part xc7z020clg400-1 -force
set bp [get_board_parts -quiet -latest_file_version {*pynq-z2*}]
if {[llength $bp] > 0} {
    set_property board_part [lindex $bp 0] [current_project]
    set preset 1
} else {
    puts "INFO: PYNQ-Z2 board files not found - using the bare part"
    set preset 0
}

set rtl {ascon_round.v ascon_core.v ham1511.v bch255.v ro_cell.v ro_array.v ro_meas.v
         ro_trng.v ro_sensor.v puf_sec_core.v spi_bridge.v puf_sec_axi.v}
foreach f $rtl { add_files -norecurse "$root/rtl/$f" }
if {$norloc} { set_property verilog_define {RO_NO_RLOC} [current_fileset] }

add_files -fileset constrs_1 -norecurse "$here/puf_sec_pins.xdc"
add_files -fileset constrs_1 -norecurse "$here/puf_sec_ro.xdc"
set_property USED_IN_SYNTHESIS false [get_files puf_sec_ro.xdc]
update_compile_order -fileset sources_1

# ---------------------------------------------------------------- block design
create_bd_design "puf_bd"
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7 processing_system7_0]
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
    -config [list make_external "FIXED_IO, DDR" apply_board_preset $preset Master "Disable" Slave "Disable"] $ps
set_property -dict [list CONFIG.PCW_USE_M_AXI_GP0 {1} CONFIG.PCW_EN_CLK0_PORT {1} \
    CONFIG.PCW_EN_RST0_PORT {1} CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {100}] $ps

set puf [create_bd_cell -type module -reference puf_sec_axi puf_sec_0]
set_property -dict [list CONFIG.N_RO {1024} CONFIG.NB {14} CONFIG.UNROLL {2} \
    CONFIG.DEF_WIN {4096} CONFIG.DEF_THR {8}] $puf

apply_bd_automation -rule xilinx.com:bd_rule:axi4 \
    -config [list Clk_master {Auto} Clk_slave {Auto} Clk_xbar {Auto} \
                  Master {/processing_system7_0/M_AXI_GP0} Slave {/puf_sec_0/s_axi} \
                  ddr_seg {Auto} intc_ip {New AXI Interconnect} master_apm {0}] \
    [get_bd_intf_pins puf_sec_0/s_axi]

foreach {name dir} {factory_sw I spi_sck I spi_mosi I spi_miso O spi_cs_n I} {
    create_bd_port -dir $dir $name
    connect_bd_net [get_bd_ports $name] [get_bd_pins puf_sec_0/$name]
}
create_bd_port -dir O -from 3 -to 0 led
connect_bd_net [get_bd_ports led] [get_bd_pins puf_sec_0/led]

assign_bd_address
validate_bd_design
save_bd_design

set wrapper [make_wrapper -files [get_files puf_bd.bd] -top]
if {$wrapper eq "" || ![file exists $wrapper]} {
    set wrapper [lindex [glob -nocomplain \
        "$proj_dir/puf_sec.gen/sources_1/bd/puf_bd/hdl/puf_bd_wrapper.v" \
        "$proj_dir/puf_sec.srcs/sources_1/bd/puf_bd/hdl/puf_bd_wrapper.v"] 0]
}
add_files -norecurse $wrapper
set_property top puf_bd_wrapper [current_fileset]
update_compile_order -fileset sources_1

# ---------------------------------------------------------------- synthesize, then fix the ROs
# v4: every RO gets the same slice, BELs, pins (ro_place.tcl -> ro_loc.xdc)
# and the same loop routing (ro_fixed_route.tcl, run just before route_design)
launch_runs synth_1 -jobs 4
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
    error "synthesis failed - see $proj_dir/puf_sec.runs/synth_1/runme.log"
}
open_run synth_1
source "$here/ro_place.tcl"
close_design
if {[llength [get_files -quiet ro_loc.xdc]] == 0} {
    add_files -fileset constrs_1 -norecurse "$here/ro_loc.xdc"
}
set_property USED_IN_SYNTHESIS false [get_files ro_loc.xdc]
set_property STEPS.ROUTE_DESIGN.TCL.PRE [file normalize "$here/ro_fixed_route.tcl"] [get_runs impl_1]

# ---------------------------------------------------------------- implement
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
    error "implementation failed - see $proj_dir/puf_sec.runs/impl_1/runme.log"
}

file mkdir $out_dir
file copy -force [lindex [glob "$proj_dir/puf_sec.runs/impl_1/*.bit"] 0] "$out_dir/puf_sec.bit"
set hwh [glob -nocomplain \
    "$proj_dir/puf_sec.gen/sources_1/bd/puf_bd/hw_handoff/puf_bd.hwh" \
    "$proj_dir/puf_sec.srcs/sources_1/bd/puf_bd/hw_handoff/puf_bd.hwh"]
file copy -force [lindex $hwh 0] "$out_dir/puf_sec.hwh"

open_run impl_1
report_utilization               -file "$out_dir/utilization.txt"
report_utilization -hierarchical -file "$out_dir/utilization_hier.txt"
report_timing_summary            -file "$out_dir/timing.txt"
report_power                     -file "$out_dir/power.txt"
report_drc                       -file "$out_dir/drc.txt"
set keep_pwd [pwd]; cd $out_dir
source "$here/ro_route_check.tcl"     ;# writes ro_route_check.csv, prints the summary
cd $keep_pwd
puts "DONE: copy $out_dir/puf_sec.bit and puf_sec.hwh to the board"
