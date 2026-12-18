//-----------------------------------------------------------------------------
// tb_gl_spi.v - smoke test of the ASIC top (puf_sec_spi_top) through SPI only,
// written so that the SAME testbench runs on
//   1. the RTL (behavioural RO model), and
//   2. the gate-level netlist from the layout flow (define GL), with the
//      SKY130 standard-cell models in unit-delay mode.
//
// In the gate-level netlist every RO is a real loop of SKY130 cells; with unit
// delays all ROs run at the same speed, so this test checks that the paths
// work (SPI, registers, Ascon-Hash256 against the official KAT, RO counters,
// scan gating), not PUF quality. ENROLL / BOOT / AUTH are covered by the RTL
// tests and the FPGA boards.
//
// RTL:  iverilog -g2012 -DSIM_RO_MODEL -o build/gl_rtl.vvp tb/tb_gl_spi.v tb/bfm.v \
//         rtl/sim/ro_env.v rtl/puf_sec_spi_top.v rtl/spi_bridge.v rtl/puf_sec_core.v \
//         rtl/ro_cell.v rtl/ro_array.v rtl/ro_meas.v rtl/ro_trng.v rtl/ro_sensor.v \
//         rtl/ascon_core.v rtl/ascon_round.v rtl/ham1511.v rtl/bch255.v && vvp -n build/gl_rtl.vvp
// GL:   see asic/README.md (Part C)
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
module tb_gl_spi;
`ifndef GL
    ro_env ro_env();                       // RO model, RTL only
`endif
    reg clk = 0; always #5 clk = ~clk;     // 100 MHz in simulation (the chip target is 50 MHz)
    reg rst_n = 0, factory = 0, scan_pad = 1;
    wire sck, mosi, cs_n, miso, miso_oe, scan_en, key_valid, tamper, dbg;

    puf_sec_spi_top dut (
        .clk(clk), .rst_n(rst_n), .factory_pin(factory), .sck(sck), .mosi(mosi), .cs_n(cs_n),
        .miso(miso), .miso_oe(miso_oe), .scan_en_pad(scan_pad), .scan_en(scan_en),
        .key_valid(key_valid), .tamper(tamper), .dbg_unlocked(dbg));
    spi_bfm #(.HALF_NS(100.0)) mcu (.sck(sck), .mosi(mosi), .cs_n(cs_n), .miso(miso_oe ? miso : 1'bz));

    integer fails = 0, passes = 0;
    task check(input cond, input [8*90-1:0] msg);
        begin if (cond) begin passes = passes + 1; $display("  PASS  %0s", msg); end
              else begin fails = fails + 1; $display("  FAIL  %0s", msg); end end
    endtask

    reg [31:0] st, er, v, ca, cb;
    reg [2047:0] hb;
    reg [7:0] e;

    task wait_clear(input integer bit_n);
        integer n;
        begin n = 0; mcu.rd(16'h004, st);
              while (st[bit_n] && n < 100000) begin mcu.rd(16'h004, st); n = n + 1; end end
    endtask
    task cmd(input [7:0] op, output [7:0] code);
        begin mcu.wr(16'h000, {24'd0, op}); wait_clear(1); mcu.rd(16'h008, er); code = er[7:0]; end
    endtask

    // byte order: KAT digests are written byte 0 first; RES holds byte 0 in bits [7:0]
    function [255:0] rev256(input [255:0] x);
        integer i; begin for (i = 0; i < 32; i = i + 1) rev256[8*i +: 8] = x[8*(31-i) +: 8]; end
    endfunction

    // Ascon-Hash256 of the KAT message 00 01 02 ... (len bytes), pushed over SPI 8 bytes per block
    task hash_kat(input integer len, input [255:0] md_kat, input [8*40-1:0] name);
        integer i, nb, k; reg [63:0] blk; reg [255:0] dg;
        begin
            mcu.wr(16'h000, 32'h07);
            i = 0;
            begin : hloop
                while (1) begin
                    nb = (len - i > 8) ? 8 : len - i;
                    blk = 64'd0;
                    for (k = 0; k < nb; k = k + 1) blk[8*k +: 8] = i + k;
                    mcu.wr(16'h010, blk[31:0]); mcu.wr(16'h014, blk[63:32]);
                    wait_clear(14);
                    mcu.wr(16'h00C, nb | (1 << 8) | (((i + 8 >= len) ? 1 : 0) << 9));
                    wait_clear(14);
                    i = i + 8;
                    if (i >= len) disable hloop;
                end
            end
            wait_clear(1);
            mcu.rd_burst(16'h070, 8, hb); dg = hb[255:0];
            check(dg == rev256(md_kat), name);
        end
    endtask

    initial begin
        repeat (5) @(negedge clk); rst_n = 1; repeat (10) @(negedge clk);

        mcu.rd(16'h0FC, v); check(v == 32'h5EC0_0001, "ID_REG = 5EC00001");
        mcu.rd(16'h0F8, v); check(v == 32'h010E_0200, "PARAMS = 010E0200 (512 pairs, NB 14, UNROLL 1)");
        mcu.wr(16'h010, 32'hCAFEF00D); mcu.rd(16'h010, v); check(v == 32'hCAFEF00D, "register write / read");
        mcu.rd_burst(16'h010, 4, hb); check(hb[31:0] == 32'hCAFEF00D, "burst read (auto-increment)");
        check(scan_en == 1'b0 && key_valid == 1'b0, "scan chain off and no key after reset");

        // Ascon-Hash256, official KAT (kat/LWC_HASH_KAT_128_256.txt)
        hash_kat( 0, 256'h0B3BE5850F2F6B98CAF29F8FDEA89B64A1FA70AA249B8F839BD53BAA304D92B2, "HASH KAT Count 1 (empty message)");
        hash_kat( 1, 256'h0728621035AF3ED2BCA03BF6FDE900F9456F5330E4B5EE23E7F6A1E70291BC80, "HASH KAT Count 2 (1 byte)");
        hash_kat( 9, 256'h94269C30E0296E1EC86655041841823EFA1927F520FD58C8E9BCE6197878C1A6, "HASH KAT Count 10 (9 bytes)");
        hash_kat(32, 256'hBD9D3D60A66B53868EAB2A5C74539A518A1F60F01EB176C60E43DEE81680B33E, "HASH KAT Count 33 (32 bytes)");

        // RO path: CHAR of pair (0, 1) and of the two sensor-side ROs, factory mode
        factory = 1; repeat (4) @(negedge clk);
        mcu.wr(16'h0C0, 32'd0 | (32'd1 << 16)); cmd(8'h0D, e);
        mcu.rd(16'h0C4, ca); mcu.rd(16'h0C8, cb);
        $display("        CHAR pair (0,1): %0d / %0d counts", ca, cb);
        check(e == 0 && ca > 100 && cb > 100, "CHAR: both ROs of pair 0 oscillate and are counted");
        mcu.wr(16'h0C0, 32'd1022 | (32'd1023 << 16)); cmd(8'h0D, e);
        mcu.rd(16'h0C4, ca); mcu.rd(16'h0C8, cb);
        $display("        CHAR pair (1022,1023): %0d / %0d counts", ca, cb);
        check(e == 0 && ca > 100 && cb > 100, "CHAR: last pair oscillates and is counted");
        factory = 0; repeat (4) @(negedge clk);
        mcu.wr(16'h0C0, 32'd0 | (32'd1 << 16)); cmd(8'h0D, e);
        check(e == 8'd3, "CHAR refused without the factory pin (NOT_FACTORY)");

        $display("--------------------------------------------------------------");
        $display("GL smoke checks passed: %0d   failed: %0d", passes, fails);
        if (fails == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL");
        $finish;
    end
endmodule
