#-----------------------------------------------------------------------------
# ro_fixed_route.tcl - give every ring oscillator the SAME loop routing (v4)
#
# Why: with the v3 bitstream, two PYNQ-Z2 boards had pair gaps that were 96 %
# the same (correlation 0.96, see hardware/README.md). Placement was already
# matched, so the remaining layout-specific delay was the routing: Vivado
# wired each loop through slightly different switch-box paths. The PUF must
# measure silicon variation only, so every loop must be wired identically.
#
# How: a loop is three nets inside one slice (NAND -> buffer 1 -> buffer 2 ->
# NAND; the NAND output also drives the divider flip-flop clock). For each
# CLB tile type used by the ROs, one reference RO is routed first, its route
# strings are read, and the same strings are applied to every other RO of
# that tile type as FIXED_ROUTE (route strings are relative to the driver,
# so they fit any RO in the same kind of tile with the same BELs and pins).
#
# Use: AFTER place_design and BEFORE route_design, e.g. as the route_design
# pre-hook:
#   Implementation settings > route_design > tcl.pre = <path>/ro_fixed_route.tcl
# (build_pynq_z2.tcl sets this automatically). Then run ro_route_check.tcl on
# the routed design: it must report every RO identical.
#-----------------------------------------------------------------------------
set log_lines {}
proc rlog {msg} { global log_lines; puts "ro_fixed_route: $msg"; lappend log_lines $msg }

proc ro_tile_type {site} {
    set t [get_tiles -of_objects $site]
    if {[catch {set ty [get_property TILE_TYPE $t]}] || $ty eq ""} { set ty [get_property TYPE $t] }
    return $ty
}
set nands [get_cells -hierarchical -filter {NAME =~ *u_ro/g_ro[*].u_ro/u_nand}]
if {[llength $nands] == 0} { set nands [get_cells -hierarchical -filter {NAME =~ *g_ro*u_nand}] }
rlog "ROs found: [llength $nands]"
if {[llength $nands] < 2} { error "ro_fixed_route: no RO cells - run on the placed design" }

# ---- 1. the three loop nets of every RO, grouped by CLB tile type
array unset NETS; array unset TYPE; array unset GROUP
foreach n $nands {
    if {![regexp {g_ro\[(\d+)\]} $n -> idx]} { continue }
    set parent [string range $n 0 [expr {[string last "/u_nand" $n] - 1}]]
    set bufs [lsort -dictionary [get_cells -hierarchical -filter "NAME =~ ${parent}/g_buf*"]]
    set nets [list [get_nets -of_objects [get_pins $n/O]] \
                   [get_nets -of_objects [get_pins [lindex $bufs 0]/O]] \
                   [get_nets -of_objects [get_pins [lindex $bufs 1]/O]]]
    set site [get_sites -of_objects $n]
    if {$site eq ""} { error "ro_fixed_route: RO $idx is not placed - run after place_design" }
    set ttype [ro_tile_type $site]
    set NETS($idx) $nets
    set TYPE($idx) $ttype
    lappend GROUP($ttype) $idx
}
foreach t [lsort [array names GROUP]] { rlog "tile type $t: [llength $GROUP($t)] ROs" }

# ---- 2. route one reference RO per tile type and read its route strings
array unset REF
foreach t [lsort [array names GROUP]] {
    set ref [lindex [lsort -integer $GROUP($t)] 0]
    route_design -nets $NETS($ref)
    set ok 1
    for {set k 0} {$k < 3} {incr k} {
        set net [lindex $NETS($ref) $k]
        set r [get_property ROUTE $net]
        if {$r eq "" || [get_property ROUTE_STATUS $net] ne "ROUTED"} { set ok 0 }
        set REF($t,$k) $r
    }
    if {!$ok} { error "ro_fixed_route: reference RO $ref ($t) did not route" }
    set REF($t,ref) $ref
    rlog "reference RO $ref for $t: [join [list $REF($t,0) $REF($t,1) $REF($t,2)] { | }]"
}

# ---- 3. apply the reference routing to every RO (reference included, to lock it)
# One RO at a time. If a copied route cannot be used (an error, or it shares a
# routing wire with an RO already fixed, ROUTE_STATUS = CONFLICTS), that RO is
# un-fixed and unrouted again, so the earlier ROs stay intact and the normal
# router routes this one freely. The build never stops here.
proc ro_unfix {nets} {
    foreach net $nets {
        catch {set_property IS_ROUTE_FIXED 0 $net}
    }
    catch {route_design -unroute -nets $nets}
}
set applied 0; set failed {}
foreach idx [lsort -integer [array names NETS]] {
    set t $TYPE($idx)
    set ok 1
    for {set k 0} {$k < 3} {incr k} {
        set net [lindex $NETS($idx) $k]
        if {[catch {set_property FIXED_ROUTE $REF($t,$k) $net} err]} {
            set ok 0; rlog "RO $idx net $k: $err"
        }
    }
    if {$ok} {
        foreach net $NETS($idx) {
            set st [get_property ROUTE_STATUS $net]
            if {$st ne "ROUTED"} { set ok 0; rlog "RO $idx: route status $st after copy" }
        }
    }
    if {$ok} {
        incr applied
    } else {
        if {$idx != $REF($t,ref)} { ro_unfix $NETS($idx) }
        lappend failed $idx
    }
}
rlog "fixed routing applied to $applied of [array size NETS] ROs"
if {[llength $failed] > 0} {
    rlog "FAILED ROs: $failed"
    rlog "(the router will route these freely; ro_route_check.tcl will list them)"
}

# keep a copy of the log next to the run
if {![catch {set fh [open [file join [pwd] ro_fixed_route.log] w]}]} {
    foreach l $log_lines { puts $fh $l }
    close $fh
}
