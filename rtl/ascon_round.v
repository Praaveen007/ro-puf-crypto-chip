//-----------------------------------------------------------------------------
// ascon_round.v
// One round of the Ascon permutation (NIST SP 800-232), purely combinational.
//
// State packing (used everywhere in this design):
//   s[ 63:  0] = x0   s[127: 64] = x1   s[191:128] = x2
//   s[255:192] = x3   s[319:256] = x4
// Each xi is the 64-bit lane value; SP 800-232 loads bytes into lanes
// little-endian, so byte j of the rate sits at bits [8j+7:8j] of x0/x1.
//
// Round = constant addition (x2 ^= rc) -> 5-bit S-box (bitsliced)
//         -> linear diffusion layer.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ascon_round (
    input  wire [319:0] s_in,
    input  wire [7:0]   rc,       // round constant
    output wire [319:0] s_out
);
    wire [63:0] x0 = s_in[ 63:  0];
    wire [63:0] x1 = s_in[127: 64];
    wire [63:0] x2 = s_in[191:128] ^ {56'd0, rc};   // constant addition
    wire [63:0] x3 = s_in[255:192];
    wire [63:0] x4 = s_in[319:256];

    // ---- substitution layer (bitsliced 5-bit S-box) ----
    wire [63:0] a0 = x0 ^ x4;
    wire [63:0] a4 = x4 ^ x3;
    wire [63:0] a2 = x2 ^ x1;
    wire [63:0] a1 = x1;
    wire [63:0] a3 = x3;

    wire [63:0] t0 = ~a0 & a1;
    wire [63:0] t1 = ~a1 & a2;
    wire [63:0] t2 = ~a2 & a3;
    wire [63:0] t3 = ~a3 & a4;
    wire [63:0] t4 = ~a4 & a0;

    wire [63:0] b0 = a0 ^ t1;
    wire [63:0] b1 = a1 ^ t2;
    wire [63:0] b2 = a2 ^ t3;
    wire [63:0] b3 = a3 ^ t4;
    wire [63:0] b4 = a4 ^ t0;

    wire [63:0] c1 = b1 ^ b0;
    wire [63:0] c0 = b0 ^ b4;
    wire [63:0] c3 = b3 ^ b2;
    wire [63:0] c2 = ~b2;
    wire [63:0] c4 = b4;

    // ---- linear diffusion layer: xi ^= ror(xi, r1) ^ ror(xi, r2) ----
    // ror(x, r) = {x[r-1:0], x[63:r]}
    wire [63:0] d0 = c0 ^ {c0[18:0], c0[63:19]} ^ {c0[27:0], c0[63:28]};
    wire [63:0] d1 = c1 ^ {c1[60:0], c1[63:61]} ^ {c1[38:0], c1[63:39]};
    wire [63:0] d2 = c2 ^ {c2[0],    c2[63:1] } ^ {c2[5:0],  c2[63:6] };
    wire [63:0] d3 = c3 ^ {c3[9:0],  c3[63:10]} ^ {c3[16:0], c3[63:17]};
    wire [63:0] d4 = c4 ^ {c4[6:0],  c4[63:7] } ^ {c4[40:0], c4[63:41]};

    assign s_out = {d4, d3, d2, d1, d0};

endmodule

`default_nettype wire
