#-----------------------------------------------------------------------------
# ro_route_check.tcl - are all ring oscillators built and wired identically? (v4)
#
# Use: open the IMPLEMENTED design, then in the Tcl Console:
#   source <path>/ro_route_check.tcl
# Writes ro_route_check.csv in the current Vivado directory (pwd shows it)
# and prints a summary. Expected for v4: every RO "identical = 1".
#
# For every RO it records the slice, tile type, the BEL of each of the five
# cells, the three loop route strings and whether they equal the routes of
# the first RO of the same tile type.
#-----------------------------------------------------------------------------
set out [file join [pwd] ro_route_check.csv]
set f [open $out w]
puts $f "ro,site,tile_type,bels,bels_ok,fixed,route_ok,identical,pips_n0,pips_n1,pips_n2"

proc ro_tile_type {site} {
    set t [get_tiles -of_objects $site]
    if {[catch {set ty [get_property TILE_TYPE $t]}] || $ty eq ""} { set ty [get_property TYPE $t] }
    return $ty
}
set nands [get_cells -hierarchical -filter {NAME =~ *u_ro/g_ro[*].u_ro/u_nand}]
if {[llength $nands] == 0} { set nands [get_cells -hierarchical -filter {NAME =~ *g_ro*u_nand}] }
puts "ROs found: [llength $nands]"

set want {D6LUT C6LUT B6LUT A6LUT AFF}
array unset REF
set rows {}
foreach n $nands {
    if {![regexp {g_ro\[(\d+)\]} $n -> idx]} { continue }
    lappend rows [list $idx $n]
}
set rows [lsort -integer -index 0 $rows]
set n_ok 0; set n_tot 0; set bad {}
foreach row $rows {
    lassign $row idx n
    set parent [string range $n 0 [expr {[string last "/u_nand" $n] - 1}]]
    set bufs [lsort -dictionary [get_cells -hierarchical -filter "NAME =~ ${parent}/g_buf*"]]
    set inv  [get_cells -quiet -hierarchical -filter "NAME =~ ${parent}/g_div*u_inv"]
    set div  [get_cells -quiet -hierarchical -filter "NAME =~ ${parent}/g_div*u_div"]
    set cells [concat $n $bufs $inv $div]
    set site [get_sites -of_objects $n]
    set ttype [ro_tile_type $site]
    set bels {}; set same_site 1
    foreach c $cells {
        lappend bels [lindex [split [get_property BEL $c] .] end]
        if {[get_sites -of_objects $c] ne $site} { set same_site 0 }
    }
    set bels_ok [expr {$same_site && $bels eq $want}]
    set nets [list [get_nets -of_objects [get_pins $n/O]] \
                   [get_nets -of_objects [get_pins [lindex $bufs 0]/O]] \
                   [get_nets -of_objects [get_pins [lindex $bufs 1]/O]]]
    set routes {}; set pips {}; set fixed 1
    foreach net $nets {
        lappend routes [get_property ROUTE $net]
        lappend pips [llength [get_pips -quiet -of_objects $net]]
        if {![get_property IS_ROUTE_FIXED $net]} { set fixed 0 }
    }
    if {![info exists REF($ttype)]} { set REF($ttype) $routes }
    set route_ok [expr {$routes eq $REF($ttype)}]
    set ident [expr {$bels_ok && $route_ok}]
    incr n_tot
    if {$ident} { incr n_ok } else { lappend bad $idx }
    puts $f "$idx,$site,$ttype,[join $bels |],$bels_ok,$fixed,$route_ok,$ident,[join $pips ,]"
}
close $f
puts "------------------------------------------------------------"
puts "ROs identical (same BELs, same slice, same loop routing as the first RO of their tile type): $n_ok / $n_tot"
foreach t [lsort [array names REF]] { puts "  tile type $t" }
if {[llength $bad] > 0} {
    puts "NOT identical: [lrange $bad 0 39][expr {[llength $bad] > 40 ? { ...} : {}}]"
}
puts "written: $out"
