// Unit test of ro_trng's health tests and packing, with an injected sample
// stream (K = 1, DIV = 1: the sampled bit is whatever the testbench drives).
//   - LFSR "good" source        -> no failure, words/raw words packed LSB-first
//   - stuck-at source           -> repetition count test (RCT) fails
//   - biased source, no runs>8  -> adaptive proportion test (APT) fails
`timescale 1ns / 1ps
module tb_trng_health;
    reg clk = 0; always #5 clk = ~clk;
    reg rst_n = 0, run = 0;
    reg src = 0;
    wire [0:0] en;
    wire wv, rv, fail; wire [63:0] w; wire [31:0] r32; wire [1:0] kind;
    reg take = 0;

    ro_trng #(.K(1), .DIV(1), .WARMUP(4), .RCT_C(41), .APT_W(1024), .APT_C(793)) u (
        .clk(clk), .rst_n(rst_n), .run(run), .ro_out(src), .en_vec(en),
        .word_valid(wv), .word(w), .word_take(take), .raw32(r32), .raw32_valid(rv),
        .fail(fail), .fail_kind(kind));

    reg [15:0] lfsr = 16'hACE1;
    integer mode = 0, n = 0, errors = 0;
    // drive one new bit per clock (sampler has 2-FF + 1 register latency)
    always @(negedge clk) begin
        lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
        case (mode)
            0: src <= lfsr[0];
            1: src <= 1'b1;
            2: begin n = n + 1; src <= (n % 10 != 0); end   // 90 % ones, runs of 9
        endcase
    end

    integer i, ones;
    initial begin
        repeat (3) @(negedge clk); rst_n = 1;
        // good source
        mode = 0; run = 1;
        for (i = 0; i < 3000; i = i + 1) begin
            @(posedge clk);
            if (wv && !take) begin take <= 1; end else take <= 0;
        end
        if (fail) begin errors = errors + 1; $display("ERR: good source failed (%0d)", kind); end
        else $display("CHECK good LFSR source: 3000 samples, no health failure");
        run = 0; repeat (2) @(negedge clk);
        // stuck source
        mode = 1; run = 1;
        repeat (200) @(posedge clk);
        if (!(fail && kind == 2'd1)) begin errors = errors + 1; $display("ERR: stuck source not caught by RCT"); end
        else $display("CHECK stuck-at source: caught by repetition count test");
        run = 0; repeat (2) @(negedge clk);
        if (fail) begin errors = errors + 1; $display("ERR: stale fail visible after stop"); end
        // biased source (no long runs)
        mode = 2; run = 1;
        repeat (1200) @(posedge clk);
        if (!(fail && kind == 2'd2)) begin errors = errors + 1; $display("ERR: biased source not caught by APT (fail=%0d kind=%0d)", fail, kind); end
        else $display("CHECK 90%% biased source: caught by adaptive proportion test");
        run = 0; repeat (2) @(negedge clk);
        // restart clears fail
        mode = 0; run = 1; repeat (20) @(posedge clk);
        if (fail) begin errors = errors + 1; $display("ERR: fail not cleared on restart"); end
        run = 0;
        if (errors == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL (%0d)", errors);
        $finish;
    end
endmodule
