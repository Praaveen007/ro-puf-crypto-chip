//-----------------------------------------------------------------------------
// bch255.v
// BCH(255,131), t = 18, over GF(2^8) with p(x) = x^8+x^4+x^3+x^2+1 (0x11D).
// Codeword bit c[i] is the coefficient of x^i. Systematic form:
//   c[123:0] = parity, c[254:124] = data d[130:0].
// Both blocks are bit-serial to keep the area small:
//   encoder: 131 cycles (LFSR over the generator polynomial)
//   decoder: 255 cycles syndromes + inversionless Berlekamp-Massey
//            (36 steps, <= 38 cycles each) + 255 cycles Chien search
// ok = 0 when the error pattern is not correctable (more than 18 errors is
// detected in practice by deg(Lambda) != number of roots; the BOOT ID check
// catches the rest).
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module bch255_enc (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         start,        // pulse: latch d and encode
    input  wire [130:0] d,
    output reg          busy,
    output reg          done,         // pulse when c is valid
    output wire [254:0] c
);
    localparam [123:0] GTAPS = 124'h1bcb6cce6906958aa17f2231050eb39;
    reg [130:0] dr;
    reg [123:0] p;
    reg [7:0]   n;
    wire        fb = dr[130] ^ p[123];
    assign c = {dr_keep, p};
    reg [130:0] dr_keep;

    always @(posedge clk) begin
        if (!rst_n) begin
            busy <= 1'b0; done <= 1'b0; dr <= 0; dr_keep <= 0; p <= 0; n <= 0;
        end else begin
            done <= 1'b0;
            if (start && !busy) begin
                busy <= 1'b1; dr <= d; dr_keep <= d; p <= 0; n <= 8'd0;
            end else if (busy) begin
                p  <= {p[122:0], 1'b0} ^ (fb ? GTAPS : 124'd0);
                dr <= {dr[129:0], 1'b0};
                n  <= n + 8'd1;
                if (n == 8'd130) begin busy <= 1'b0; done <= 1'b1; end
            end
        end
    end
endmodule

module bch255_dec (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         start,        // pulse: latch r and decode
    input  wire [254:0] r,
    output reg          busy,
    output reg          done,         // pulse when d / ok / nerr are valid
    output reg          ok,
    output reg  [7:0]   nerr,         // errors found (valid when ok)
    output wire [130:0] d
);
    localparam integer T = 18;

    // GF(2^8) multiply, p(x) = 0x11D
    function [7:0] gmul(input [7:0] a, input [7:0] b);
        integer k;
        reg [7:0] acc, aa;
        begin
            acc = 8'd0; aa = a;
            for (k = 0; k < 8; k = k + 1) begin
                if (b[k]) acc = acc ^ aa;
                aa = {aa[6:0], 1'b0} ^ (aa[7] ? 8'h1D : 8'h00);
            end
            gmul = acc;
        end
    endfunction
    // alpha^e for 0 <= e < 255 (constant function)
    function [7:0] apow(input integer e);
        integer k;
        reg [7:0] x;
        begin
            x = 8'd1;
            for (k = 0; k < e; k = k + 1) x = {x[6:0], 1'b0} ^ (x[7] ? 8'h1D : 8'h00);
            apow = x;
        end
    endfunction

    localparam [2:0] D_IDLE = 3'd0, D_SYN = 3'd1, D_DISC = 3'd2, D_UPD = 3'd3,
                     D_CHL = 3'd4, D_CHI = 3'd5, D_END = 3'd6;
    reg [2:0]   st;
    reg [254:0] rr;
    reg [7:0]   idx;                  // bit index / loop counter
    reg [7:0]   S   [0:2*T];          // S[0] is held at 0 (BM reads S[1..2T]; declaring it keeps the read mux fully driven)
    reg [7:0]   lam [0:T];
    reg [7:0]   B   [0:T];
    reg [7:0]   v   [0:T];
    reg [7:0]   dlt, gam;
    reg [5:0]   rs;                   // BM step r = 1..2T
    reg [5:0]   L;
    reg [5:0]   j;
    reg         swap;
    assign d = rr[254:124];

    // discrepancy term lam[j] * S[rs - j]
    wire [5:0]  sidx  = rs - j;
    wire [7:0]  sval  = (j <= rs - 6'd1 && sidx >= 6'd1) ? S[sidx] : 8'd0;
    wire [7:0]  dterm = gmul(lam[j[4:0]], sval);
    // update term for coefficient j: gam*lam[j] ^ dlt*B[j-1]
    wire [7:0]  bprev = (j == 6'd0) ? 8'd0 : B[j[4:0] - 5'd1];
    wire [7:0]  tnew  = gmul(gam, lam[j[4:0]]) ^ gmul(dlt, bprev);
    // Chien sum
    reg  [7:0]  vsum;
    integer q;
    always @(*) begin
        vsum = 8'd0;
        for (q = 0; q <= T; q = q + 1) vsum = vsum ^ v[q];
    end

    integer m;
    always @(posedge clk) begin
        if (!rst_n) begin
            st <= D_IDLE; busy <= 1'b0; done <= 1'b0; ok <= 1'b0; nerr <= 8'd0;
            rr <= 0; idx <= 0; dlt <= 0; gam <= 0; rs <= 0; L <= 0; j <= 0; swap <= 1'b0;
            for (m = 0; m <= 2*T; m = m + 1) S[m] <= 8'd0;
            for (m = 0; m <= T; m = m + 1) begin lam[m] <= 8'd0; B[m] <= 8'd0; v[m] <= 8'd0; end
        end else begin
            done <= 1'b0;
            case (st)
            D_IDLE: if (start) begin
                busy <= 1'b1; rr <= r; idx <= 8'd254; st <= D_SYN;
                for (m = 0; m <= 2*T; m = m + 1) S[m] <= 8'd0;
            end
            D_SYN: begin                                  // Horner, MSB first
                for (m = 1; m <= 2*T; m = m + 1) S[m] <= gmul(S[m], apow(m)) ^ {7'd0, rr[idx]};
                if (idx == 8'd0) begin
                    st <= D_DISC; rs <= 6'd1; j <= 6'd0; dlt <= 8'd0; L <= 6'd0; gam <= 8'd1;
                    for (m = 0; m <= T; m = m + 1) begin
                        lam[m] <= (m == 0) ? 8'd1 : 8'd0;
                        B[m]   <= (m == 0) ? 8'd1 : 8'd0;
                    end
                end
                idx <= idx - 8'd1;
            end
            D_DISC: begin                                 // dlt = sum lam[j] S[r-j]
                dlt <= dlt ^ dterm;
                if (j == L || j == T) begin
                    st <= D_UPD; j <= T;
                end else j <= j + 6'd1;
            end
            D_UPD: begin                                  // j = T down to 0
                if (j == T) swap <= (dlt != 8'd0) && ({L, 1'b0} <= {1'b0, rs} - 7'd1);
                lam[j[4:0]] <= tnew;
                if ((j == T) ? ((dlt != 8'd0) && ({L, 1'b0} <= {1'b0, rs} - 7'd1)) : swap)
                    B[j[4:0]] <= lam[j[4:0]];
                else
                    B[j[4:0]] <= bprev;
                if (j == 6'd0) begin
                    if (swap) begin L <= rs - L; gam <= dlt; end
                    if (rs == 2*T) begin
                        st <= D_CHL;
                    end else begin
                        st <= D_DISC; rs <= rs + 6'd1; j <= 6'd0; dlt <= 8'd0;
                    end
                end else j <= j - 6'd1;
            end
            D_CHL: begin                                  // load Chien registers
                for (m = 0; m <= T; m = m + 1) v[m] <= lam[m];
                idx <= 8'd0; nerr <= 8'd0; st <= D_CHI;
            end
            D_CHI: begin                                  // test x = alpha^-idx
                if (vsum == 8'd0) begin
                    rr[idx] <= ~rr[idx];
                    nerr <= nerr + 8'd1;
                end
                for (m = 0; m <= T; m = m + 1) v[m] <= gmul(v[m], apow((255 - m) % 255));
                if (idx == 8'd254) st <= D_END;
                idx <= idx + 8'd1;
            end
            D_END: begin
                ok   <= (L <= T) && (nerr == {2'd0, L});
                busy <= 1'b0; done <= 1'b1; st <= D_IDLE;
            end
            default: st <= D_IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
