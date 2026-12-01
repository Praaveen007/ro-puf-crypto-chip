//-----------------------------------------------------------------------------
// ham1511.v
// Hamming(15,11) single-error-correcting code used by the code-offset fuzzy
// extractor. Bit c[p-1] is codeword position p (1..15); parity bits sit at
// positions 1, 2, 4, 8 and data bits d[0..10] at 3,5,6,7,9,10,11,12,13,14,15.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ham1511_enc (
    input  wire [10:0] d,
    output wire [14:0] c
);
    wire p1 = d[0]^d[1]^d[3]^d[4]^d[6]^d[8]^d[10];
    wire p2 = d[0]^d[2]^d[3]^d[5]^d[6]^d[9]^d[10];
    wire p4 = d[1]^d[2]^d[3]^d[7]^d[8]^d[9]^d[10];
    wire p8 = d[4]^d[5]^d[6]^d[7]^d[8]^d[9]^d[10];
    //         15     14    13    12    11    10    9     8   7     6     5     4   3     2   1
    assign c = {d[10], d[9], d[8], d[7], d[6], d[5], d[4], p8, d[3], d[2], d[1], p4, d[0], p2, p1};
endmodule

module ham1511_dec (
    input  wire [14:0] c,
    output wire [10:0] d,
    output wire        corrected      // a (single) error was corrected
);
    wire [3:0] s;
    assign s[0] = c[0]^c[2]^c[4]^c[6]^c[8]^c[10]^c[12]^c[14];
    assign s[1] = c[1]^c[2]^c[5]^c[6]^c[9]^c[10]^c[13]^c[14];
    assign s[2] = c[3]^c[4]^c[5]^c[6]^c[11]^c[12]^c[13]^c[14];
    assign s[3] = c[7]^c[8]^c[9]^c[10]^c[11]^c[12]^c[13]^c[14];

    wire [14:0] flip = (s == 4'd0) ? 15'd0 : (15'd1 << (s - 4'd1));
    wire [14:0] cc   = c ^ flip;

    assign d = {cc[14], cc[13], cc[12], cc[11], cc[10], cc[9], cc[8], cc[6], cc[5], cc[4], cc[2]};
    assign corrected = (s != 4'd0);
endmodule

`default_nettype wire
