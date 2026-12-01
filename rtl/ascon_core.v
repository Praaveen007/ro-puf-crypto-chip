//-----------------------------------------------------------------------------
// ascon_core.v
// Unified Ascon engine (NIST SP 800-232): Ascon-AEAD128 encrypt/decrypt and
// Ascon-Hash256 on ONE shared 320-bit permutation datapath.
//
//  * UNROLL = rounds computed per clock (1, 2 or 4). It trades LUTs for
//    throughput: p12 takes 12/UNROLL cycles, p8 takes 8/UNROLL cycles.
//  * Padding, domain separation, key whitening, the extra all-padding block
//    and tag generation/verification are all done in hardware: software just
//    streams blocks and marks the last one.
//  * Hash256's IV-plus-p12 initial state is a constant, so it is hard-wired
//    (saves 12 rounds per hash).
//  * The key is an input from the key vault; it is never driven onto any
//    output. In decrypt mode tag_out is forced to 0 (only tag_ok leaves the
//    core) so the bus can never reveal a valid tag for a forged message.
//  * The internal state is wiped at the end of every operation.
//
// Block interface (valid/ready), byte j of a block at blk_data[8j+7:8j]:
//   AEAD : rate 16 bytes. Send AD blocks (type 0) then message blocks
//          (type 1). Non-last blocks must be full. The last block of each
//          phase has blk_last = 1 and 0..16 bytes. Empty AD: send no AD
//          blocks (or one 0-byte last AD block). Empty message: one 0-byte
//          last message block.
//   Hash : rate 8 bytes (blk_bytes 0..8, low 64 bits of blk_data), type is
//          ignored. Same last-block rules.
//
// Latency (UNROLL = u): AEAD init 12/u, each non-last block 8/u,
//   finalisation 12/u (+8/u when the last block is full). One cycle to
//   accept each block.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ascon_core #(
    parameter integer UNROLL = 2            // 1, 2 or 4
)(
    input  wire         clk,
    input  wire         rst_n,              // synchronous, active low

    // command
    input  wire         start,              // 1-cycle pulse, accepted when idle/done
    input  wire [1:0]   mode,               // 0 = AEAD enc, 1 = AEAD dec, 2 = Hash256
    input  wire [127:0] key,                // from key vault
    input  wire [127:0] nonce,
    input  wire [127:0] tag_in,             // expected tag (decrypt)

    // block input
    input  wire         blk_valid,
    output wire         blk_ready,
    input  wire         blk_type,           // 0 = associated data, 1 = message
    input  wire [127:0] blk_data,
    input  wire [4:0]   blk_bytes,          // 0..16 (hash: 0..8)
    input  wire         blk_last,

    // block output (ciphertext when encrypting, plaintext when decrypting)
    output reg          out_valid,          // 1-cycle pulse
    output reg  [127:0] out_data,           // unused bytes are zero
    output reg  [4:0]   out_bytes,

    // status / results
    output wire         busy,               // operation in progress
    output wire         computing,          // permutation running this cycle
    output reg          done,
    output reg  [127:0] tag_out,            // encrypt only (0 in decrypt mode)
    output reg          tag_ok,             // decrypt result
    output reg  [255:0] hash_out,
    output reg          error               // protocol misuse, sticky until next start
);

    //--------------------------------------------------------------------------
    // constants
    //--------------------------------------------------------------------------
    localparam [1:0] M_ENC = 2'd0, M_DEC = 2'd1, M_HASH = 2'd2;

    localparam [1:0] S_IDLE = 2'd0, S_PERM = 2'd1, S_WAIT = 2'd2, S_DONE = 2'd3;

    localparam [2:0] AP_INIT   = 3'd0,  // after init p12: key whitening
                     AP_BLK    = 3'd1,  // after a normal block: wait for next
                     AP_ADPAD  = 3'd2,  // AD ended on a full block: absorb pad block
                     AP_ADEND  = 3'd3,  // AD finished: domain separation
                     AP_MSGPAD = 3'd4,  // msg ended on a full block: pad + final
                     AP_FINAL  = 3'd5,  // after final p12: tag
                     AP_HPAD   = 3'd6,  // hash msg ended on a full block: pad
                     AP_SQ     = 3'd7;  // hash squeeze

    localparam [63:0]  IV_AEAD128 = 64'h00001000808C0001;
    // Ascon-Hash256 state after IV || 0^256 and p12 (precomputed)
    localparam [319:0] HASH_INIT  = {64'h1A5C464906C5976D, 64'h3C7FD4A4D56A4DB3,
                                     64'hAE65396C6B34B81A, 64'h4BC3A01E333751D2,
                                     64'h9B1E5494E934D681};

    //--------------------------------------------------------------------------
    // registers
    //--------------------------------------------------------------------------
    reg [319:0] S;            // x4..x0
    reg [1:0]   state;
    reg [2:0]   ap;           // action when the running permutation ends
    reg [3:0]   rnd;          // index of next round (0..11); p8 starts at 4
    reg [1:0]   op;           // latched mode
    reg         ph_msg;       // AEAD phase: 0 = AD, 1 = message
    reg         ad_seen;      // at least one AD block absorbed
    reg [1:0]   sq;           // hash squeeze counter

    wire [63:0] K0 = key[63:0];
    wire [63:0] K1 = key[127:64];

    assign blk_ready = (state == S_WAIT);
    assign busy      = (state == S_PERM) || (state == S_WAIT);
    assign computing = (state == S_PERM);

    //--------------------------------------------------------------------------
    // permutation datapath: UNROLL rounds per clock
    //--------------------------------------------------------------------------
    wire [319:0] chain [0:UNROLL];
    assign chain[0] = S;

    genvar g;
    generate
        for (g = 0; g < UNROLL; g = g + 1) begin : g_round
            wire [3:0] ri = rnd + g;
            wire [7:0] rc = {4'hF - ri, ri};
            ascon_round u_round (.s_in(chain[g]), .rc(rc), .s_out(chain[g+1]));
        end
    endgenerate

    /* verilator lint_off WIDTHTRUNC */
    localparam [3:0] U4 = UNROLL;
    /* verilator lint_on WIDTHTRUNC */

    wire [319:0] s_rnd     = chain[UNROLL];
    wire         perm_last = ({1'b0, rnd} + {1'b0, U4}) >= 5'd12;

    //--------------------------------------------------------------------------
    // absorb / squeeze datapath for one input block (combinational)
    //--------------------------------------------------------------------------
    wire        is_hash  = (op == M_HASH);
    wire [4:0]  rate     = is_hash ? 5'd8 : 5'd16;
    wire [4:0]  rbytes   = (blk_bytes > rate) ? rate : blk_bytes;
    wire        pad_en   = blk_last && (rbytes < rate);
    wire        full_blk = (rbytes == rate);
    wire        dec_msg  = (op == M_DEC) && blk_type;

    reg  [127:0] mask, padv;
    integer j;
    always @(*) begin
        for (j = 0; j < 16; j = j + 1) begin
            mask[8*j +: 8] = (j < {27'd0, rbytes}) ? 8'hFF : 8'h00;
            padv[8*j +: 8] = (pad_en && (j == {27'd0, rbytes})) ? 8'h01 : 8'h00;
        end
    end

    wire [127:0] X    = S[127:0];                                    // rate lanes x1:x0
    wire [127:0] d    = (dec_msg ? (blk_data ^ X) : blk_data) & mask;
    wire [127:0] Xn   = X ^ d ^ padv;                                // absorbed rate
    wire [127:0] outv = dec_msg ? d : (Xn & mask);                   // pt or ct bytes

    // final tag from the state leaving the last permutation
    wire [127:0] tag_calc = {s_rnd[319:256] ^ K1, s_rnd[255:192] ^ K0};

    //--------------------------------------------------------------------------
    // control
    //--------------------------------------------------------------------------
    always @(posedge clk) begin
        if (!rst_n) begin
            S         <= 320'd0;
            state     <= S_IDLE;
            ap        <= AP_BLK;
            rnd       <= 4'd0;
            op        <= M_ENC;
            ph_msg    <= 1'b0;
            ad_seen   <= 1'b0;
            sq        <= 2'd0;
            out_valid <= 1'b0;
            out_data  <= 128'd0;
            out_bytes <= 5'd0;
            done      <= 1'b0;
            tag_out   <= 128'd0;
            tag_ok    <= 1'b0;
            hash_out  <= 256'd0;
            error     <= 1'b0;
        end else begin
            out_valid <= 1'b0;

            case (state)
            //------------------------------------------------------------------
            S_IDLE, S_DONE: begin
                if (start) begin
                    op       <= mode;
                    done     <= 1'b0;
                    error    <= 1'b0;
                    tag_ok   <= 1'b0;
                    tag_out  <= 128'd0;
                    hash_out <= 256'd0;
                    out_data <= 128'd0;
                    out_bytes<= 5'd0;
                    ad_seen  <= 1'b0;
                    sq       <= 2'd0;
                    case (mode)
                        M_ENC, M_DEC: begin
                            S      <= {nonce[127:64], nonce[63:0], K1, K0, IV_AEAD128};
                            ph_msg <= 1'b0;
                            rnd    <= 4'd0;          // p12
                            ap     <= AP_INIT;
                            state  <= S_PERM;
                        end
                        M_HASH: begin
                            S      <= HASH_INIT;
                            ph_msg <= 1'b1;
                            state  <= S_WAIT;
                        end
                        default: begin               // undefined mode
                            error  <= 1'b1;
                            done   <= 1'b1;
                            state  <= S_DONE;
                        end
                    endcase
                end
            end

            //------------------------------------------------------------------
            S_PERM: begin
                if (!perm_last) begin
                    S   <= s_rnd;
                    rnd <= rnd + U4;
                end else begin
                    case (ap)
                    AP_INIT: begin                   // S ^= 0^192 || K
                        S     <= s_rnd ^ {K1, K0, 192'd0};
                        state <= S_WAIT;
                    end
                    AP_BLK: begin
                        S     <= s_rnd;
                        state <= S_WAIT;
                    end
                    AP_ADPAD: begin                  // absorb 0x01 || 0^120, then p8
                        S     <= s_rnd ^ 320'd1;
                        rnd   <= 4'd4;
                        ap    <= AP_ADEND;
                    end
                    AP_ADEND: begin                  // domain separation: x4 ^= 1<<63
                        S      <= s_rnd ^ {1'b1, 319'd0};
                        ph_msg <= 1'b1;
                        state  <= S_WAIT;
                    end
                    AP_MSGPAD: begin                 // pad block + key into x2,x3, then p12
                        S     <= s_rnd ^ {64'd0, K1, K0, 64'd0, 64'd1};
                        rnd   <= 4'd0;
                        ap    <= AP_FINAL;
                    end
                    AP_FINAL: begin
                        tag_out <= (op == M_DEC) ? 128'd0 : tag_calc;
                        tag_ok  <= (op == M_DEC) ? ~|(tag_calc ^ tag_in) : 1'b0;
                        S       <= 320'd0;           // wipe state
                        done    <= 1'b1;
                        state   <= S_DONE;
                    end
                    AP_HPAD: begin                   // hash pad block, then p12
                        S     <= s_rnd ^ 320'd1;
                        rnd   <= 4'd0;
                        ap    <= AP_SQ;
                        sq    <= 2'd0;
                    end
                    default: begin                   // AP_SQ: squeeze 64 bits
                        hash_out[64*sq +: 64] <= s_rnd[63:0];
                        if (sq == 2'd3) begin
                            S     <= 320'd0;         // wipe state
                            done  <= 1'b1;
                            state <= S_DONE;
                        end else begin
                            S     <= s_rnd;
                            sq    <= sq + 2'd1;
                            rnd   <= 4'd0;
                        end
                    end
                    endcase
                end
            end

            //------------------------------------------------------------------
            S_WAIT: begin
                if (blk_valid) begin
                    // non-last blocks must be full
                    if (!blk_last && !full_blk)
                        error <= 1'b1;

                    if (is_hash) begin
                        //------------------------- Hash256 ---------------------
                        S[127:0] <= Xn;
                        rnd      <= 4'd0;            // p12 for every hash permutation
                        sq       <= 2'd0;
                        state    <= S_PERM;
                        ap       <= !blk_last ? AP_BLK : (pad_en ? AP_SQ : AP_HPAD);

                    end else if (!ph_msg && !blk_type) begin
                        //------------------------- AEAD: associated data -------
                        if (blk_last && rbytes == 5'd0 && !ad_seen) begin
                            S[319] <= ~S[319];       // empty AD: domain separation only
                            ph_msg <= 1'b1;
                        end else begin
                            ad_seen  <= 1'b1;
                            S[127:0] <= Xn;
                            rnd      <= 4'd4;        // p8
                            state    <= S_PERM;
                            ap       <= !blk_last ? AP_BLK : (pad_en ? AP_ADEND : AP_ADPAD);
                        end

                    end else if (blk_type && (ph_msg || !ad_seen)) begin
                        //------------------------- AEAD: message ---------------
                        // (a message block with no AD sent: do domain separation now)
                        out_valid <= 1'b1;
                        out_data  <= outv;
                        out_bytes <= rbytes;
                        ph_msg    <= 1'b1;
                        if (!blk_last) begin
                            S[127:0] <= Xn;
                            if (!ph_msg) S[319] <= ~S[319];
                            rnd      <= 4'd4;        // p8
                            ap       <= AP_BLK;
                        end else if (pad_en) begin
                            // last partial block: absorb with pad, key into x2,x3, p12
                            S[127:0]   <= Xn;
                            S[191:128] <= S[191:128] ^ K0;
                            S[255:192] <= S[255:192] ^ K1;
                            if (!ph_msg) S[319] <= ~S[319];
                            rnd      <= 4'd0;        // p12
                            ap       <= AP_FINAL;
                        end else begin
                            // last block is full: p8, then a padding-only block
                            S[127:0] <= Xn;
                            if (!ph_msg) S[319] <= ~S[319];
                            rnd      <= 4'd4;        // p8
                            ap       <= AP_MSGPAD;
                        end
                        state <= S_PERM;

                    end else begin
                        //------------------------- protocol error --------------
                        // AD block after the message started, or a message block
                        // before the AD phase was closed: drop it, flag error.
                        error <= 1'b1;
                    end
                end
            end

            default: state <= S_IDLE;
            endcase
        end
    end

    // parameter check (simulation only)
    // synthesis translate_off
    initial begin
        if (!(UNROLL == 1 || UNROLL == 2 || UNROLL == 4)) begin
            $display("ascon_core: UNROLL must be 1, 2 or 4 (got %0d)", UNROLL);
            $finish;
        end
    end
    // synthesis translate_on

endmodule

`default_nettype wire
