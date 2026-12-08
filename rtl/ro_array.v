//-----------------------------------------------------------------------------
// ro_array.v
// NT ring oscillators with individual enables.
//   RO 0 .. N_RO-1       : PUF ROs (pairs 2i / 2i+1); the first K also feed
//                          the TRNG XOR sampler.
//   RO N_RO .. N_RO+1    : two dedicated sensor ROs (never used for the PUF,
//                          so sensor readouts cannot leak PUF bits).
//-----------------------------------------------------------------------------
`timescale 1ns / 1fs
`default_nettype none

module ro_array #(
    parameter integer NT       = 66,
    parameter integer STAGES   = 3,
    parameter integer SIM_CHIP = 0
)(
    input  wire [NT-1:0] en,
    output wire [NT-1:0] ro_out
);
    genvar i;
    generate
        for (i = 0; i < NT; i = i + 1) begin : g_ro
            ro_cell #(.STAGES(STAGES), .IDX(i), .SIM_CHIP(SIM_CHIP))
                u_ro (.en(en[i]), .out(ro_out[i]));
        end
    endgenerate
endmodule

`default_nettype wire
