//-----------------------------------------------------------------------------
// ro_env.v  (SIMULATION ONLY - never synthesised)
// Global "physics" knobs for the behavioural ring-oscillator model in
// ro_cell.v (compiled with -DSIM_RO_MODEL). Every testbench instantiates it
// once as "ro_env ro_env();" at its top level; ro_cell reads the knobs as
// ro_env.<name> (upward hierarchical reference - works in Icarus and in the
// Vivado simulator).
//
// Every RO i of chip c gets a fixed random frequency offset (manufacturing
// variation, seeded by chip_seed + chip id + RO index), a temperature
// coefficient with its own random spread, and random per-half-period jitter.
// The testbench changes vdd, dT, stuck at run time to emulate voltage
// attacks, temperature drift and a dead entropy source.
//
// Defaults are calibrated to the large-scale RO-PUF characterisation of
// Maiti, Casarona, McHale, Schaumont, "A Large Scale Characterization of
// RO-PUF", IEEE HOST 2010 (125 Spartan-3E FPGAs): intra-chip RO frequency
// spread ~0.75 %, a few % extra unstable bits over 35-65 C, and voltage
// changes hurting reliability more than temperature. Still a MODEL, not data.
//-----------------------------------------------------------------------------
`timescale 1ns / 1fs

module ro_env;
    real    hp_nom_ns  = 2.0;      // nominal half period -> 250 MHz
    real    sigma_rel  = 0.0075;   // 0.75 % RO-to-RO frequency spread
    real    tc0        = 0.0008;   // 0.08 % frequency drop per degC
    real    tc_spread  = 0.04;     // RO-to-RO spread of the temp. coefficient
    real    vc_spread  = 0.02;     // RO-to-RO spread of the supply sensitivity
    real    vdd        = 1.0;      // relative supply (f ~ vdd^(1+v_i))
    real    dT         = 0.0;      // temperature offset from enrollment, degC
    integer jitter_fs  = 3000;     // 3 ps rms jitter per half period
    integer chip_seed  = 12345;
    integer jitter_seed = 777;
    integer stuck      = 0;        // 1 = every RO stops oscillating

    initial begin
        if ($value$plusargs("CHIP_SEED=%d", chip_seed)) ;
        if ($value$plusargs("JIT_SEED=%d", jitter_seed)) ;
    end
endmodule
