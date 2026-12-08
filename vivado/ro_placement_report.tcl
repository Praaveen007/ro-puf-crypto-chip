#-----------------------------------------------------------------------------
# ro_placement_report.tcl - where did Vivado put each ring oscillator?
#
# Board data showed the RO frequencies fall into separate clusters (layout
# bias). This dumps, for every RO, the slice, slice type, LUT positions and
# routing size of its loop, so the cause can be found and the placement fixed.
#
# Use: open the IMPLEMENTED design (Flow > Open Implemented Design), then in
# the Tcl Console:
#   source C:/path/to/puf_sec_chip/vivado/ro_placement_report.tcl
# Output: ro_placement.csv in the current Vivado directory (pwd shows it).
#-----------------------------------------------------------------------------
set out [file join [pwd] ro_placement.csv]
set f [open $out w]
puts $f "ro,nand_site,site_type,nand_bel,buf_sites,buf_bels,same_site,clock_region,loop_nodes,loop_pips"

set nands [get_cells -hierarchical -filter {NAME =~ *u_ro/g_ro[*].u_ro/u_nand}]
if {[llength $nands] == 0} {
    # module-reference / block-design hierarchy may use different separators
    set nands [get_cells -hierarchical -filter {NAME =~ *g_ro*u_nand}]
}
puts "ROs found: [llength $nands]"

foreach n $nands {
    if {![regexp {g_ro\[(\d+)\]} $n -> idx]} { continue }
    set site  [get_sites -of_objects $n]
    set stype [get_property SITE_TYPE $site]
    set bel   [lindex [split [get_property BEL $n] .] end]
    set cr    [get_property CLOCK_REGION $site]
    set parent [string range $n 0 [expr {[string last "/u_nand" $n] - 1}]]
    set bufs  [get_cells -quiet -hierarchical -filter "NAME =~ ${parent}/g_buf*"]
    set bsites {}; set bbels {}
    foreach b $bufs {
        lappend bsites [get_sites -of_objects $b]
        lappend bbels  [lindex [split [get_property BEL $b] .] end]
    }
    set same [expr {[llength [lsort -unique [concat $site $bsites]]] == 1}]
    # routing of every net inside the loop (nand output + buffer outputs)
    set nodes 0; set pips 0
    foreach net [get_nets -quiet -of_objects [concat $n $bufs] -filter {TYPE == SIGNAL}] {
        incr nodes [llength [get_nodes -quiet -of_objects $net]]
        incr pips  [llength [get_pips  -quiet -of_objects $net]]
    }
    puts $f "$idx,$site,$stype,$bel,[join $bsites |],[join $bbels |],$same,$cr,$nodes,$pips"
}
close $f
puts "written: $out"
