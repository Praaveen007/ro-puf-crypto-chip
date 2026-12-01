//-----------------------------------------------------------------------------
// ro_trng.v
// True random bit source on the same RO array: the outputs of K free-running
// ROs are XORed and sampled by the system clock every DIV cycles (the
// classic RO-XOR TRNG). The randomness is the accumulated timing jitter.
//
// Online health tests on every raw sample (after WARMUP samples), in the
// style of NIST SP 800-90B section 4.4:
//   RCT : repetition count test  - fail if RCT_C identical samples in a row
//   APT : adaptive proportion    - fail if, in a window of APT_W samples, the
//                                  first sample value occurs APT_C times
// Cutoffs are generated for an ASSUMED min-entropy of 0.5 bit/sample and
// alpha = 2^-20 (scripts/health_cutoffs.py). The real entropy must be measured
// on hardware (TRNG_RAW command + NIST SP 800-90B tools).
//
// Raw samples are never output in normal mode: the controller conditions them
// with Ascon-Hash256 (64 samples per hash block).
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ro_trng #(
    parameter integer K      = 16,     // ROs XORed
    parameter integer DIV    = 8,      // sample every DIV clocks
    parameter integer WARMUP = 128,    // discarded samples after start
    parameter integer RCT_C  = 41,
    parameter integer APT_W  = 1024,
    parameter integer APT_C  = 793
)(
    input  wire         clk,
    input  wire         rst_n,
    input  wire         run,            // level: enables ROs and sampling
    input  wire [K-1:0] ro_out,
    output wire [K-1:0] en_vec,
    // conditioned-path interface: 64 samples per word
    output reg          word_valid,
    output reg  [63:0]  word,
    input  wire         word_take,      // consumer took 'word'
    // characterisation interface: 32 raw samples
    output reg  [31:0]  raw32,
    output reg          raw32_valid,
    output reg          raw32_stb,      // 1-cycle pulse per new raw32 word (capture buffer)
    // health status
    output wire         fail,           // valid while running (latched by the controller)
    output reg  [1:0]   fail_kind       // 1 = RCT, 2 = APT
);
    reg fail_r;
    reg first;
    assign fail = fail_r && run && !first;   // hides a stale flag from an earlier run
    assign en_vec = {K{run}};

    // --------------- sampler
    wire x = ^ro_out;
    (* ASYNC_REG = "TRUE" *) reg s1, s2;
    always @(posedge clk) begin s1 <= x; s2 <= s1; end

    reg [15:0] div_c;
    reg [15:0] warm;
    reg        smp_v;
    reg        smp;

    always @(posedge clk) begin
        if (!rst_n || !run) begin
            div_c <= 16'd0; warm <= 16'd0; smp_v <= 1'b0; smp <= 1'b0;
        end else begin
            smp_v <= 1'b0;
            if (div_c == DIV - 1) begin
                div_c <= 16'd0;
                if (warm < WARMUP) warm <= warm + 1'b1;
                else begin smp_v <= 1'b1; smp <= s2; end
            end else div_c <= div_c + 1'b1;
        end
    end

    // --------------- health tests
    reg        rct_last;
    reg [15:0] rct_cnt;
    reg        apt_ref;
    reg [15:0] apt_pos, apt_cnt;

    always @(posedge clk) begin
        if (!rst_n || !run) begin
            rct_last <= 1'b0; rct_cnt <= 16'd0;
            apt_ref <= 1'b0; apt_pos <= 16'd0; apt_cnt <= 16'd0;
            first <= 1'b1;
            if (!rst_n) begin fail_r <= 1'b0; fail_kind <= 2'd0; end
        end else begin
            if (run && first && !smp_v) begin fail_r <= 1'b0; fail_kind <= 2'd0; end
            if (smp_v) begin
                first <= 1'b0;
                // RCT
                if (!first && smp == rct_last) begin
                    rct_cnt <= rct_cnt + 1'b1;
                    if (rct_cnt + 1'b1 >= RCT_C - 1) begin fail_r <= 1'b1; fail_kind <= 2'd1; end
                end else begin
                    rct_cnt <= 16'd0;
                end
                rct_last <= smp;
                // APT
                if (apt_pos == 16'd0) begin
                    apt_ref <= smp; apt_cnt <= 16'd1; apt_pos <= 16'd1;
                end else begin
                    if (smp == apt_ref) begin
                        apt_cnt <= apt_cnt + 1'b1;
                        if (apt_cnt + 1'b1 >= APT_C) begin fail_r <= 1'b1; fail_kind <= 2'd2; end
                    end
                    apt_pos <= (apt_pos == APT_W - 1) ? 16'd0 : apt_pos + 1'b1;
                end
            end
        end
    end

    // --------------- packing: 64-bit words (conditioning) and 32-bit raw words
    reg [63:0] sh;
    reg [6:0]  shn;
    reg [31:0] sh32;
    reg [5:0]  sh32n;

    always @(posedge clk) begin
        if (!rst_n || !run) begin
            sh <= 64'd0; shn <= 7'd0; word_valid <= 1'b0; word <= 64'd0;
            sh32 <= 32'd0; sh32n <= 6'd0; raw32_stb <= 1'b0;
            if (!rst_n) begin raw32 <= 32'd0; raw32_valid <= 1'b0; end
            else raw32_valid <= 1'b0;
        end else begin
            if (word_take) word_valid <= 1'b0;
            raw32_stb <= 1'b0;
            if (smp_v) begin
                if (shn == 7'd63) begin
                    if (!word_valid || word_take) begin
                        word <= {smp, sh[63:1]};
                        word_valid <= 1'b1;
                    end                                 // else: word dropped
                    shn <= 7'd0;
                end else shn <= shn + 1'b1;
                sh <= {smp, sh[63:1]};

                if (sh32n == 6'd31) begin
                    raw32 <= {smp, sh32[31:1]};
                    raw32_valid <= 1'b1;
                    raw32_stb   <= 1'b1;
                    sh32n <= 6'd0;
                end else sh32n <= sh32n + 1'b1;
                sh32 <= {smp, sh32[31:1]};
            end
        end
    end
endmodule

`default_nettype wire
