//-----------------------------------------------------------------------------
// tb_trng_cap.v - TRNG capture buffer (TRNG_CAP command, FPGA build only)
//   * every captured word equals the raw word produced by ro_trng, in order
//     (contiguous samples: what NIST SP 800-90B needs)
//   * CAP_LEN limits the length; 0 = whole buffer; other words untouched
//   * factory pin required; CAP_DATA reads 0 outside factory mode
//   * a dead entropy source is flagged in CAP_LEN[24] (RCT) but still captured
//   * a core built without the buffer (CAP_AW = 0, the ASIC) answers BAD_CMD
// Small core (N_RO = 64, NB = 2, 64-word buffer) to keep the run short.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps

module tb_trng_cap;
    reg clk = 0, rst_n = 0, fac = 0;
    always #5 clk = ~clk;

    ro_env ro_env();                       // RO physics model (simulation only)

    reg         req = 0, we = 0;
    reg  [9:0]  addr = 0;
    reg  [31:0] wdata = 0;
    wire [31:0] rdata, rdata0;
    wire        ack, ack0;

    puf_sec_core #(.N_RO(64), .NB(2), .ECC(0), .DEF_WIN(64), .CAP_AW(6), .SIM_CHIP(3)) dut (
        .clk(clk), .rst_n(rst_n), .factory_pin(fac),
        .bus_req(req), .bus_we(we), .bus_addr(addr), .bus_wdata(wdata),
        .bus_ack(ack), .bus_rdata(rdata),
        .key_valid_o(), .tamper_o(), .dbg_unlocked_o(), .busy_o());

    reg req0 = 0, we0 = 0; reg [9:0] addr0 = 0; reg [31:0] wdata0 = 0;
    puf_sec_core #(.N_RO(64), .NB(2), .ECC(0), .DEF_WIN(64), .CAP_AW(0), .SIM_CHIP(4)) dut0 (
        .clk(clk), .rst_n(rst_n), .factory_pin(1'b1),
        .bus_req(req0), .bus_we(we0), .bus_addr(addr0), .bus_wdata(wdata0),
        .bus_ack(ack0), .bus_rdata(rdata0),
        .key_valid_o(), .tamper_o(), .dbg_unlocked_o(), .busy_o());

    localparam CMD = 10'h000, STATUS = 10'h004, ERR = 10'h008, CYC = 10'h0E0,
               CAPLEN = 10'h0EC, CAPIDX = 10'h0F0, CAPDATA = 10'h0F4;

    integer errors = 0, checks = 0;
    task check(input cond, input [8*72-1:0] what);
        begin
            checks = checks + 1;
            if (cond) $display("  PASS  %0s", what);
            else begin errors = errors + 1; $display("  FAIL  %0s", what); end
        end
    endtask

    task wr(input [9:0] a, input [31:0] d);
        begin @(negedge clk); req = 1; we = 1; addr = a; wdata = d; @(negedge clk); req = 0; we = 0; end
    endtask
    task rd(input [9:0] a, output [31:0] d);
        begin @(negedge clk); req = 1; we = 0; addr = a; #1 d = rdata; @(negedge clk); req = 0; end
    endtask
    task cmd(input [7:0] op, output [7:0] e);
        reg [31:0] s;
        begin
            wr(CMD, op); s = 32'h2;
            while (s[1]) rd(STATUS, s);
            rd(ERR, s); e = s[7:0];
        end
    endtask

    // reference: every raw word ro_trng hands to the buffer, in order
    reg [31:0] refw [0:63];
    integer    nref = 0;
    always @(posedge clk)
        if (dut.st == 5'd24 && dut.t_raw_stb) begin
            if (nref < 64) refw[nref] <= dut.t_raw;
            nref <= nref + 1;
        end

    function integer popc(input [31:0] x);
        integer k;
        begin popc = 0; for (k = 0; k < 32; k = k + 1) popc = popc + x[k]; end
    endfunction

    reg [31:0] d, first [0:63];
    reg [7:0]  e;
    integer    i, ones, same, mism;

    initial begin
        repeat (5) @(negedge clk); rst_n = 1; repeat (5) @(negedge clk);
        // the ASIC-build core only answers one command at the end: switch its
        // tamper sensor off so the dead-source test below does not trip it
        @(negedge clk); req0 = 1; we0 = 1; addr0 = 10'h058; wdata0 = 32'h0; @(negedge clk); req0 = 0; we0 = 0;

        $display("== capture buffer present, size field");
        rd(CAPLEN, d);
        check(d[23:16] == 8'd6, "CAP_LEN[23:16] reports a 2^6-word buffer");

        $display("== factory pin required");
        cmd(8'h11, e);
        check(e == 8'd3, "TRNG_CAP without the factory pin -> NOT_FACTORY");

        fac = 1; repeat (4) @(negedge clk);
        $display("== full-buffer capture (CAP_LEN = 0)");
        wr(CAPLEN, 0); nref = 0;
        cmd(8'h11, e);
        check(e == 8'd0, "TRNG_CAP completes with OK");
        check(nref == 64, "exactly 64 words produced while capturing");
        rd(CYC, d);
        // + warm-up (1024) + up to one sensor measurement in progress (v4 window 1024)
        check(d >= 64 * 32 * 8 && d < 64 * 32 * 8 + 3000, "cycles = 64 words x 32 samples x 8 clk (+ warm-up, + sensor)");
        mism = 0; ones = 0; same = 0;
        for (i = 0; i < 64; i = i + 1) begin
            wr(CAPIDX, i); rd(CAPDATA, d);
            first[i] = d;
            if (d !== refw[i]) mism = mism + 1;
            ones = ones + popc(d);
            if (i > 0 && d == first[i-1]) same = same + 1;
        end
        check(mism == 0, "every buffer word equals the raw word, in order (contiguous)");
        $display("        ones: %0d of 2048 raw bits (%0d %%)", ones, ones * 100 / 2048);
        check(ones > 2048 * 40 / 100 && ones < 2048 * 60 / 100, "raw bits not stuck (40..60 % ones)");
        check(same == 0, "no repeated consecutive words");
        rd(CAPLEN, d);
        check(d[24] == 1'b0, "no health-test failure on a healthy source");

        $display("== short capture (CAP_LEN = 5)");
        wr(CAPLEN, 5); nref = 0;
        cmd(8'h11, e);
        check(e == 8'd0 && nref == 5, "5 words captured");
        mism = 0;
        for (i = 0; i < 64; i = i + 1) begin
            wr(CAPIDX, i); rd(CAPDATA, d);
            if (i < 5 && d !== refw[i]) mism = mism + 1;
            if (i >= 5 && d !== first[i]) mism = mism + 1;
        end
        check(mism == 0, "words 0..4 new, words 5..63 untouched");
        check(refw[0] != first[0], "a restarted capture gives new data");

        $display("== CAP_DATA hidden outside factory mode");
        fac = 0; repeat (4) @(negedge clk);
        wr(CAPIDX, 1); rd(CAPDATA, d);
        check(d == 32'd0, "CAP_DATA reads 0 without the factory pin");
        fac = 1; repeat (4) @(negedge clk);

        $display("== dead entropy source");
        ro_env.stuck = 1;
        wr(CAPLEN, 8); cmd(8'h11, e);
        rd(CAPLEN, d);
        check(e == 8'd0, "capture still completes (raw data is the point)");
        check(d[24] == 1'b1 && d[26:25] == 2'd1, "CAP_LEN[24] flags the failure, kind = RCT");
        ro_env.stuck = 0;
        wr(CAPLEN, 8); cmd(8'h11, e); rd(CAPLEN, d);
        check(d[24] == 1'b0, "flag clears on the next healthy capture");

        $display("== ASIC build (CAP_AW = 0)");
        @(negedge clk); req0 = 1; we0 = 1; addr0 = CMD; wdata0 = 32'h11; @(negedge clk); req0 = 0; we0 = 0;
        repeat (20) @(negedge clk);
        addr0 = ERR; req0 = 1; #1 d = rdata0; @(negedge clk); req0 = 0;
        $display("        ASIC core ERR = %0d, STATUS st = %0d", d[7:0], dut0.st);
        check(d[7:0] == 8'd2, "TRNG_CAP -> BAD_CMD when no buffer is built");
        addr0 = CAPLEN; req0 = 1; #1 d = rdata0; @(negedge clk); req0 = 0;
        check(d[23:16] == 8'd0, "CAP_LEN[23:16] = 0 on the ASIC build");

        $display("checks: %0d, errors: %0d", checks, errors);
        if (errors == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL");
        $finish;
    end

    initial begin #20_000_000; $display("RESULT: FAIL (timeout)"); $finish; end
endmodule
