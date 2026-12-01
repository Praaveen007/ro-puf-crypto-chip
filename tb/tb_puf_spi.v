//-----------------------------------------------------------------------------
// tb_puf_spi.v - the microcontroller view: the ASIC top (puf_sec_spi_top,
// UNROLL = 1) driven only through SPI mode 0 at 5 MHz, like an STM32/ESP32.
// Also proves that the scan-enable output is gated by the PUF-locked debug.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
module tb_puf_spi;
    ro_env ro_env();                       // RO physics model (simulation only); ro_cell finds it as ro_env.<knob>
    reg clk = 0; always #5 clk = ~clk;
    reg rst_n = 0, factory = 0, scan_pad = 1;
    wire sck, mosi, cs_n, miso, miso_oe, scan_en, key_valid, tamper, dbg;

    puf_sec_spi_top #(.N_RO(1024), .NB(14), .UNROLL(1), .DEF_WIN(1024), .SIM_CHIP(5)) dut (
        .clk(clk), .rst_n(rst_n), .factory_pin(factory), .sck(sck), .mosi(mosi), .cs_n(cs_n),
        .miso(miso), .miso_oe(miso_oe), .scan_en_pad(scan_pad), .scan_en(scan_en),
        .key_valid(key_valid), .tamper(tamper), .dbg_unlocked(dbg));
    spi_bfm #(.HALF_NS(100.0)) mcu (.sck(sck), .mosi(mosi), .cs_n(cs_n), .miso(miso_oe ? miso : 1'bz));
    ref_mac tester (.clk(clk));

    integer fails = 0, passes = 0;
    task check(input cond, input [8*90-1:0] msg);
        begin if (cond) begin passes = passes + 1; $display("  PASS  %0s", msg); end
              else begin fails = fails + 1; $display("  FAIL  %0s", msg); end end
    endtask

    reg [31:0] st, er, v;
    task cmd(input [7:0] op, output [7:0] e);
        integer n;
        begin
            mcu.wr(16'h000, {24'd0, op});
            n = 0; mcu.rd(16'h004, st);
            while (st[1] && n < 100000) begin mcu.rd(16'h004, st); n = n + 1; end
            mcu.rd(16'h008, er); e = er[7:0];
        end
    endtask
    task wr128(input [15:0] a, input [127:0] d);
        begin mcu.wr_burst(a, 4, {1920'd0, d}); end
    endtask
    task rd128(input [15:0] a, output [127:0] d);
        reg [2047:0] b; begin mcu.rd_burst(a, 4, b); d = b[127:0]; end
    endtask

    reg [7:0] e;
    reg [2047:0] helper, hb;
    reg [127:0] r1, r2, kdbg, dn, tok, id1, id2, tg;
    initial begin
        repeat (5) @(negedge clk); rst_n = 1; repeat (10) @(negedge clk);
        mcu.rd(16'h0FC, v); check(v == 32'h5EC0_0001, "SPI read of ID register");
        mcu.wr(16'h010, 32'hCAFEF00D); mcu.rd(16'h010, v); check(v == 32'hCAFEF00D, "SPI write/read round trip");
        mcu.rd_burst(16'h010, 4, hb); check(hb[31:0] == 32'hCAFEF00D, "SPI burst read (auto-increment)");
        check(scan_en == 1'b0, "scan chain disabled while debug is locked (pad = 1)");

        factory = 1; repeat (4) @(negedge clk);
        cmd(8'h01, e); check(e == 0 && key_valid, "ENROLL over SPI");
        mcu.rd_burst(16'h100, 28, helper);
        rd128(16'h090, id1); rd128(16'h0B0, kdbg);
        check(id1 != 0 && kdbg != 0, "helper data, ID and debug key read over SPI (burst)");
        wr128(16'h020, 128'hC0FFEE);
        cmd(8'h03, e); rd128(16'h060, r1); check(e == 0 && r1 != 0, "AUTH over SPI");
        factory = 0;

        @(negedge clk); rst_n = 0; repeat (5) @(negedge clk); rst_n = 1; repeat (5) @(negedge clk);
        check(!key_valid, "after reset: no key");
        mcu.wr_burst(16'h100, 28, helper);
        cmd(8'h02, e); rd128(16'h090, id2); check(e == 0 && id2 == id1, "BOOT over SPI with helper burst-written -> same ID");
        wr128(16'h020, 128'hC0FFEE);
        cmd(8'h03, e); rd128(16'h060, r2); check(r2 == r1, "same challenge -> same response after power cycle");

        // encrypt 16 bytes, then decrypt
        wr128(16'h020, 128'h1234); wr128(16'h010, 128'h00112233445566778899aabbccddeeff);
        mcu.wr(16'h000, 32'h05);
        mcu.wr(16'h00C, {22'd0, 1'b1, 1'b1, 3'd0, 5'd16});
        repeat (200) @(negedge clk);
        rd128(16'h040, r2); cmd(8'h00, e);
        mcu.rd(16'h004, st); while (st[1]) mcu.rd(16'h004, st);
        rd128(16'h060, tg);
        wr128(16'h030, tg); wr128(16'h010, r2);
        mcu.wr(16'h000, 32'h06);
        mcu.wr(16'h00C, {22'd0, 1'b1, 1'b1, 3'd0, 5'd16});
        repeat (200) @(negedge clk);
        mcu.rd(16'h004, st); while (st[1]) mcu.rd(16'h004, st);
        rd128(16'h040, r1);
        check(st[5] && r1 == 128'h00112233445566778899aabbccddeeff, "ENC then DEC over SPI -> tag OK, plaintext back");

        // PUF-locked debug gates the scan chain
        cmd(8'h09, e); rd128(16'h0A0, dn);
        tester.mac(kdbg, dn, 8'h44, tok);
        wr128(16'h030, tok);
        cmd(8'h0A, e);
        check(e == 0 && dbg && scan_en && !key_valid, "valid token -> debug open, scan enabled, keys wiped");
        cmd(8'h0B, e);
        check(!dbg && !scan_en, "DBG_LOCK -> scan disabled again");

        $display("--------------------------------------------------------------");
        $display("SPI checks passed: %0d   failed: %0d", passes, fails);
        if (fails == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL");
        $finish;
    end
endmodule
