// Gate-level simulation only: a delay model for the RO delay cells.
// The SKY130 Verilog models give combinational cells zero delay, so a ring
// oscillator in the netlist would loop forever in zero time. scripts/gl_prep.py
// renames the RO delay cells (those with g_ro in their instance name) to this
// module, which has a fixed 0.5 ns delay (about the real tt value). The same
// cell type used by the layout tool for hold fixing elsewhere keeps the library
// model.
`timescale 1ns / 1ps
module gl_ro_dly (input wire A, output wire X);
    assign #0.5 X = A;
endmodule
