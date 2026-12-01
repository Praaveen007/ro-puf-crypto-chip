## Ring-oscillator constraints (implementation only).

## 1. The ROs are intentional combinational loops.
set_property ALLOW_COMBINATORIAL_LOOPS TRUE \
    [get_nets -of_objects [get_pins -hierarchical -filter {NAME =~ *u_nand/O}]]

## 2. Keep all ROs together in one clock region so they see similar
##    supply/temperature (better PUF reliability, cleaner sensor baseline).
##    1026 ROs x 1 slice each fit in CLOCKREGION_X1Y1 (~2200 slices).
create_pblock pb_ro
add_cells_to_pblock [get_pblocks pb_ro] \
    [get_cells -hierarchical -filter {NAME =~ *u_core/u_ro/* && (REF_NAME == LUT1 || REF_NAME == LUT2)}]
resize_pblock [get_pblocks pb_ro] -add {CLOCKREGION_X1Y1}

## 3. The RO-clocked counters have no clock definition, so Vivado does not
##    time them; they are read only after the ROs have stopped (rtl/ro_meas.v).
##    Expect "unconstrained clock / no_clock" notes for these counters.
## The TRNG samples asynchronous RO edges on purpose.
set_false_path -to [get_cells -hierarchical -filter {NAME =~ *u_trng/s1_reg}]
