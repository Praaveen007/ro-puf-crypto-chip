//-----------------------------------------------------------------------------
// tb_puf_system.v - full outcome matrix of the PUF security chip over AXI.
// Two chips with different "silicon" (SIM_CHIP 1 and 2). The physics knobs
// live in ro_env (temperature, supply, stuck oscillators); the system clock
// period can be changed to emulate clock tampering.
//
// Every check prints "PASS"/"FAIL"; crypto results are also written to a
// transcript (sim/transcript.txt) that scripts/check_transcript.py verifies
// independently against the Python Ascon reference.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps

module tb_puf_system;
    ro_env ro_env();                       // RO physics model (simulation only); ro_cell finds it as ro_env.<knob>
    // ------------------------------------------------------------ clock / reset
    real half = 5.0;
    reg  clk = 0;
    always #(half) clk = ~clk;
    reg  rstA = 0, rstB = 0;
    reg  facA = 0, facB = 0;

    // opcodes, registers, errors (mirror of puf_sec_core)
    localparam [7:0] OP_ENROLL = 1, OP_BOOT = 2, OP_AUTH = 3, OP_SESSION = 4, OP_ENC = 5,
                     OP_DEC = 6, OP_HASH = 7, OP_RAND = 8, OP_DBG_CHAL = 9, OP_DBG_UNLOCK = 10,
                     OP_DBG_LOCK = 11, OP_ZEROIZE = 12, OP_CHAR = 13, OP_TRNG_RAW = 14,
                     OP_CLR_TAMPER = 15, OP_ABORT = 16;
    localparam [9:0] R_CMD = 10'h000, R_STATUS = 10'h004, R_ERR = 10'h008, R_BLK = 10'h00C,
                     R_DIN = 10'h010, R_NONCE = 10'h020, R_TAGIN = 10'h030, R_DOUT = 10'h040,
                     R_OUTB = 10'h050, R_PUFCFG = 10'h054, R_SENSCFG = 10'h058, R_SENSWIN = 10'h05C,
                     R_TAG = 10'h060, R_RES = 10'h070, R_ID = 10'h090, R_DBGN = 10'h0A0,
                     R_KDBG = 10'h0B0, R_CHARIDX = 10'h0C0, R_CHARA = 10'h0C4, R_CHARB = 10'h0C8,
                     R_TRNGRAW = 10'h0CC, R_SBASE0 = 10'h0D0, R_SNMEAS = 10'h0DC, R_CYC = 10'h0E0,
                     R_TAMPCNT = 10'h0E4, R_DBGST = 10'h0E8, R_PARAMS = 10'h0F8, R_IDREG = 10'h0FC,
                     R_HELPER = 10'h100;
    localparam integer HWORDS = 29;     // N_RO = 1024, BCH(255,131): 1 + 16 + 8 + 4
    localparam integer NPAIR  = 512;
    localparam integer KEEP   = 260;    // stable pairs wanted at enrollment (255 + margin)
    localparam [15:0]  WIN    = 16'd512;
    // STATUS bits
    localparam ST_BUSY = 1, ST_DONE = 2, ST_KEY = 3, ST_SESS = 4, ST_TAGOK = 5, ST_BLKRDY = 6,
               ST_TAMPER = 7, ST_DBG = 8, ST_FAC = 9, ST_ERR = 10, ST_SENEN = 11, ST_TFAIL = 12,
               ST_DBGN = 13, ST_PEND = 14, ST_KDBGV = 15, ST_BUSERR = 16, ST_REJ = 17;

    // ------------------------------------------------------------ DUTs + BFMs
    wire [9:0]  a_awaddr, a_araddr, b_awaddr, b_araddr;
    wire        a_awvalid, a_awready, a_wvalid, a_wready, a_bvalid, a_bready,
                a_arvalid, a_arready, a_rvalid, a_rready;
    wire        b_awvalid, b_awready, b_wvalid, b_wready, b_bvalid, b_bready,
                b_arvalid, b_arready, b_rvalid, b_rready;
    wire [31:0] a_wdata, a_rdata, b_wdata, b_rdata;
    wire [1:0]  a_bresp, a_rresp, b_bresp, b_rresp;
    wire [3:0] ledA, ledB;
    wire misoA, misoB;

    puf_sec_axi #(.N_RO(1024), .NB(14), .UNROLL(2), .DEF_WIN(512), .SIM_CHIP(1)) dutA (
        .s_axi_aclk(clk), .s_axi_aresetn(rstA),
        .s_axi_awaddr(a_awaddr), .s_axi_awprot(3'd0), .s_axi_awvalid(a_awvalid), .s_axi_awready(a_awready),
        .s_axi_wdata(a_wdata), .s_axi_wstrb(4'hF), .s_axi_wvalid(a_wvalid), .s_axi_wready(a_wready),
        .s_axi_bresp(a_bresp), .s_axi_bvalid(a_bvalid), .s_axi_bready(a_bready),
        .s_axi_araddr(a_araddr), .s_axi_arprot(3'd0), .s_axi_arvalid(a_arvalid), .s_axi_arready(a_arready),
        .s_axi_rdata(a_rdata), .s_axi_rresp(a_rresp), .s_axi_rvalid(a_rvalid), .s_axi_rready(a_rready),
        .factory_sw(facA), .spi_sck(1'b0), .spi_mosi(1'b0), .spi_miso(misoA), .spi_cs_n(1'b1), .led(ledA));

    puf_sec_axi #(.N_RO(1024), .NB(14), .UNROLL(2), .DEF_WIN(512), .SIM_CHIP(2)) dutB (
        .s_axi_aclk(clk), .s_axi_aresetn(rstB),
        .s_axi_awaddr(b_awaddr), .s_axi_awprot(3'd0), .s_axi_awvalid(b_awvalid), .s_axi_awready(b_awready),
        .s_axi_wdata(b_wdata), .s_axi_wstrb(4'hF), .s_axi_wvalid(b_wvalid), .s_axi_wready(b_wready),
        .s_axi_bresp(b_bresp), .s_axi_bvalid(b_bvalid), .s_axi_bready(b_bready),
        .s_axi_araddr(b_araddr), .s_axi_arprot(3'd0), .s_axi_arvalid(b_arvalid), .s_axi_arready(b_arready),
        .s_axi_rdata(b_rdata), .s_axi_rresp(b_rresp), .s_axi_rvalid(b_rvalid), .s_axi_rready(b_rready),
        .factory_sw(facB), .spi_sck(1'b0), .spi_mosi(1'b0), .spi_miso(misoB), .spi_cs_n(1'b1), .led(ledB));

    axi_bfm bfmA (.clk(clk), .awaddr(a_awaddr), .awvalid(a_awvalid), .awready(a_awready),
        .wdata(a_wdata), .wvalid(a_wvalid), .wready(a_wready), .bvalid(a_bvalid), .bready(a_bready),
        .araddr(a_araddr), .arvalid(a_arvalid), .arready(a_arready), .rdata(a_rdata),
        .rvalid(a_rvalid), .rready(a_rready));
    axi_bfm bfmB (.clk(clk), .awaddr(b_awaddr), .awvalid(b_awvalid), .awready(b_awready),
        .wdata(b_wdata), .wvalid(b_wvalid), .wready(b_wready), .bvalid(b_bvalid), .bready(b_bready),
        .araddr(b_araddr), .arvalid(b_arvalid), .arready(b_arready), .rdata(b_rdata),
        .rvalid(b_rvalid), .rready(b_rready));

    ref_mac tester (.clk(clk));

    // ------------------------------------------------------------ bookkeeping
    integer fails = 0, passes = 0, tr;
    integer cap_k; reg cap_ok;
    task check(input cond, input [8*100-1:0] msg);
        begin
            if (cond) begin passes = passes + 1; $display("  PASS  %0s", msg); end
            else      begin fails  = fails  + 1; $display("  FAIL  %0s", msg);
                if ($test$plusargs("STOP_ON_FAIL")) begin $display("RESULT: FAIL (stopped at first failure)"); $finish; end
            end
        end
    endtask

    task wr(input c, input [9:0] a, input [31:0] d);
        begin if (c == 0) bfmA.wr(a, d); else bfmB.wr(a, d); end
    endtask
    task rd(input c, input [9:0] a, output [31:0] d);
        begin if (c == 0) bfmA.rd(a, d); else bfmB.rd(a, d); end
    endtask
    task wr128(input c, input [9:0] a, input [127:0] v);
        integer i; begin for (i = 0; i < 4; i = i + 1) wr(c, a + 4*i, v[32*i +: 32]); end
    endtask
    task rd128(input c, input [9:0] a, output [127:0] v);
        integer i; reg [31:0] t; begin for (i = 0; i < 4; i = i + 1) begin rd(c, a + 4*i, t); v[32*i +: 32] = t; end end
    endtask
    task rd256(input c, input [9:0] a, output [255:0] v);
        integer i; reg [31:0] t; begin for (i = 0; i < 8; i = i + 1) begin rd(c, a + 4*i, t); v[32*i +: 32] = t; end end
    endtask

    reg [31:0] st, er;
    task wait_idle(input c);
        integer n;
        begin
            n = 0; rd(c, R_STATUS, st);
            while (st[ST_BUSY] && n < 200000) begin rd(c, R_STATUS, st); n = n + 1; end
            rd(c, R_ERR, er);
        end
    endtask
    // run a non-stream command, return error code
    task cmd(input c, input [7:0] op, output [7:0] e);
        begin wr(c, R_CMD, {24'd0, op}); wait_idle(c); e = er[7:0]; end
    endtask

    task power_cycle(input c);
        begin
            @(negedge clk); if (c == 0) rstA = 0; else rstB = 0;
            repeat (5) @(negedge clk);
            if (c == 0) rstA = 1; else rstB = 1;
            repeat (5) @(negedge clk);
        end
    endtask

    // ------------------------------------------------------------ white-box peeks
    // (testbench privilege only: used to prove key derivation in the transcript)
    reg [130:0] sA_peek, sB_peek;
    reg         s_watch = 1'b0, s_seen = 1'b0;   // did s_reg ever hold a value during a watched command?
    always @(posedge clk) if (s_watch && dutA.u_core.s_reg != 0) s_seen <= 1'b1;
    reg [254:0] rA_peek, rB_peek;
    reg [1023:0] twords; integer tw_n;
    always @(posedge clk) begin
        if (dutA.u_core.st == 5'd10 && dutA.u_core.hsel == 1'b0) sA_peek <= dutA.u_core.s_reg;
        if (dutB.u_core.st == 5'd10 && dutB.u_core.hsel == 1'b0) sB_peek <= dutB.u_core.s_reg;
        if (dutA.u_core.st == 5'd9) rA_peek <= dutA.u_core.r_sel;
        if (dutB.u_core.st == 5'd9) rB_peek <= dutB.u_core.r_sel;
        if (dutA.u_core.st == 5'd3) tw_n <= 0;
        if (dutA.u_core.t_take) begin twords[64*tw_n +: 64] <= dutA.u_core.t_word; tw_n <= tw_n + 1; end
    end

    // ------------------------------------------------------------ helper data
    reg [31:0] helperA [0:HWORDS-1];
    reg [31:0] helperB [0:HWORDS-1];
    task read_helper(input c);
        integer i; reg [31:0] t;
        begin for (i = 0; i < HWORDS; i = i + 1) begin rd(c, R_HELPER + 4*i, t);
            if (c == 0) helperA[i] = t; else helperB[i] = t; end end
    endtask
    task write_helper(input c, input src);       // src: 0 = A's helper, 1 = B's
        integer i;
        begin for (i = 0; i < HWORDS; i = i + 1) wr(c, R_HELPER + 4*i, src == 0 ? helperA[i] : helperB[i]); end
    endtask
    task tr_helper(input c);
        integer i;
        begin
            $fwrite(tr, " helper=");
            for (i = HWORDS - 1; i >= 0; i = i - 1) $fwrite(tr, "%h", (c == 0) ? helperA[i] : helperB[i]);
        end
    endtask

    // ------------------------------------------------------------ stream helpers
    reg [8*256-1:0] ad_b, pt_b, ct_b, pt2_b;
    integer seed = 99;
    task fill_rand(output [8*256-1:0] b, input integer n);
        integer i; begin b = 0; for (i = 0; i < n; i = i + 1) b[8*i +: 8] = $random(seed); end
    endtask
    task tr_bytes(input [8*16-1:0] name, input [8*256-1:0] b, input integer n);
        integer i; begin $fwrite(tr, " %0s=", name); for (i = 0; i < n; i = i + 1) $fwrite(tr, "%02h", b[8*i +: 8]); end
    endtask
    task push_blk(input c, input [127:0] d, input [4:0] nb, input ty, input la);
        integer n;
        begin
            wr128(c, R_DIN, d);
            n = 0; rd(c, R_STATUS, st);
            while (st[ST_PEND] && n < 10000) begin rd(c, R_STATUS, st); n = n + 1; end
            wr(c, R_BLK, {22'd0, la, ty, 3'd0, nb});
            n = 0; rd(c, R_STATUS, st);
            while (st[ST_PEND] && n < 10000) begin rd(c, R_STATUS, st); n = n + 1; end
        end
    endtask
    // AEAD stream. dec = 0: encrypt pt -> ct; dec = 1: decrypt ct -> pt2
    task aead(input c, input dec, input ks, input [127:0] n, input integer adl, input integer msgl,
              input [127:0] tag_expect, output [127:0] tag_o, output ok);
        integer i, k, nb; reg [127:0] o; reg [31:0] t;
        begin
            if (dec) pt2_b = 0; else ct_b = 0;
            wr128(c, R_NONCE, n);
            if (dec) wr128(c, R_TAGIN, tag_expect);
            wr(c, R_CMD, {23'd0, ks, (dec ? OP_DEC : OP_ENC)});
            for (i = 0; i < adl; i = i + 16) begin
                nb = (adl - i > 16) ? 16 : adl - i;
                push_blk(c, ad_b[8*i +: 128] & ((128'd1 << (8*nb)) - 1), nb, 1'b0, (i + 16 >= adl));
            end
            i = 0;
            begin : mloop
                while (1) begin
                    nb = (msgl - i > 16) ? 16 : msgl - i;
                    push_blk(c, (dec ? ct_b[8*i +: 128] : pt_b[8*i +: 128]) & ((128'd1 << (8*nb)) - 1),
                             nb, 1'b1, (i + 16 >= msgl));
                    rd128(c, R_DOUT, o);
                    for (k = 0; k < nb; k = k + 1)
                        if (dec) pt2_b[8*(i+k) +: 8] = o[8*k +: 8]; else ct_b[8*(i+k) +: 8] = o[8*k +: 8];
                    i = i + 16;
                    if (i >= msgl) disable mloop;
                end
            end
        end
    endtask

    task hash_msg(input c, input integer ml, output [255:0] dg);
        integer i, nb;
        begin
            wr(c, R_CMD, {24'd0, OP_HASH});
            i = 0;
            begin : hloop
                while (1) begin
                    nb = (ml - i > 8) ? 8 : ml - i;
                    push_blk(c, {64'd0, pt_b[8*i +: 64]} & ((128'd1 << (8*nb)) - 1), nb, 1'b1, (i + 8 >= ml));
                    i = i + 8;
                    if (i >= ml) disable hloop;
                end
            end
            wait_idle(c);
            rd256(c, R_RES, dg);
        end
    endtask


    // ------------------------------------------------------------ factory calibration
    // Read every RO pair once (CHAR, factory pin required), then choose the
    // largest threshold that still keeps KEEP stable pairs.
    task calibrate(input c, output [15:0] thr);
        integer k, d, cum, t; reg [31:0] a, b; reg [7:0] ee;
        begin
            for (k = 0; k < 4096; k = k + 1) hist[k] = 0;
            for (k = 0; k < NPAIR; k = k + 1) begin
                wr(c, R_CHARIDX, (2*k) | ((2*k + 1) << 16));
                cmd(c, OP_CHAR, ee); rd(c, R_CHARA, a); rd(c, R_CHARB, b);
                d = (a > b) ? a - b : b - a; if (d > 4095) d = 4095;
                hist[d] = hist[d] + 1;
            end
            cum = 0; t = 4095;
            while (t > 0 && cum + hist[t] < KEEP) begin cum = cum + hist[t]; t = t - 1; end
            thr = t;
        end
    endtask

    // ------------------------------------------------------------ test body
    reg [7:0]   e;
    reg [31:0]  v, v2;
    reg [127:0] idA, idA2, idB, kdbgA, r1, r1b, r2, r1x, ksessA, tg, tg2, tok, dn, kpk;
    reg [255:0] dg, rnd1, rnd2;
    reg         ok;
    reg [127:0] nn;
    reg [15:0]  thrA, thrB;
    integer     hist [0:4095];
    integer     hdAB;
    integer     i, j, leak, corr;

    initial begin
        tr = $fopen("sim/transcript.txt", "w");
        if (tr == 0) tr = $fopen("transcript.txt", "w");   // Vivado xsim runs in its own folder
        repeat (5) @(negedge clk);
        rstA = 1;            // chip B stays powered off until the clone test
        $fwrite(tr, "PARAMS N_RO=1024 NB=14 ECC=1\n");
        repeat (10) @(negedge clk);

        $display("== 1. identity and access rules");
        rd(0, R_IDREG, v);  check(v == 32'h5EC0_0001, "ID register = 0x5EC00001");
        rd(0, R_PARAMS, v); check(v[15:0] == 512 && v[23:16] == 8'hB1, "params: 512 PUF pairs, code id 0xB1 = BCH(255,131)");
        cmd(0, OP_ENROLL, e); check(e == 3, "ENROLL without factory pin -> E_NOT_FACTORY");
        cmd(0, OP_AUTH, e);   check(e == 4, "AUTH without key -> E_NO_KEY");
        cmd(0, 8'h77, e);     check(e == 2, "unknown opcode -> E_BAD_CMD");
        cmd(0, OP_CHAR, e);   check(e == 3, "CHAR (raw PUF data) without factory pin -> E_NOT_FACTORY");
        wr(0, R_BLK, 32'h210); rd(0, R_STATUS, st); check(st[ST_BUSERR], "block push with no stream -> bus error flag");

        $display("== 2. factory enrollment of chip A");
        facA = 1; repeat (4) @(negedge clk);
        wr(0, R_PUFCFG, {16'd2000, WIN});
        cmd(0, OP_ENROLL, e); check(e == 7, "ENROLL with threshold 2000 -> E_FEW_STABLE (not enough stable pairs)");
        calibrate(0, thrA);
        $display("        factory calibration: threshold %0d counts keeps the %0d most stable of 512 pairs", thrA, KEEP);
        wr(0, R_PUFCFG, {thrA, WIN});
        cmd(0, OP_ENROLL, e); check(e == 0, "ENROLL chip A -> OK");
        rd(0, R_STATUS, st);  check(st[ST_KEY] && st[ST_KDBGV], "key valid, debug key visible once");
        rd(0, R_ERR, v);      $display("        stable pairs = %0d of 512 (need >= 255)", v[31:16]);
        rd128(0, R_ID, idA);  rd128(0, R_KDBG, kdbgA);
        check(idA != 0 && kdbgA != 0, "device ID and debug key produced");
        read_helper(0);
        $fwrite(tr, "ENROLL chip=A s=%h rsel=%h id=%h kdbg=%h kauth=%h kdata=%h", sA_peek, rA_peek,
                idA, kdbgA, dutA.u_core.k_auth, dutA.u_core.k_data);
        tr_helper(0); $fwrite(tr, " words=%h\n", twords);
        rd128(0, R_KDBG, kpk); check(kpk == kdbgA, "KDBG readable right after ENROLL (factory)");
        cmd(0, OP_ZEROIZE, e); rd128(0, R_KDBG, kpk); check(kpk == 0, "KDBG gone after the next command");
        check(dutA.u_core.s_reg == 0 && dutA.u_core.r_sel == 0, "secret s and raw response wiped from registers");
        check(dutA.u_core.g_bch.u_enc.dr_keep == 0 && dutA.u_core.g_bch.u_dec.rr == 0, "BCH codec holds no copy of s");

        $display("== 3. boot (key reconstruction) after power cycle");
        facA = 0; power_cycle(0);
        rd(0, R_STATUS, st); check(!st[ST_KEY], "no key after power-up");
        cmd(0, OP_BOOT, e); check(e == 8, "BOOT without helper data -> E_HELPER");
        write_helper(0, 0);
        cmd(0, OP_BOOT, e); check(e == 0, "BOOT with helper data -> OK");
        rd128(0, R_ID, idA2); check(idA2 == idA, "reconstructed ID equals enrolled ID");
        rd(0, R_ERR, v); $display("        corrected bits = %0d, cycles = (see transcript)", v[15:8]);
        check(dutA.u_core.g_bch.u_dec.rr == 0 && dutA.u_core.s_reg == 0, "after BOOT: decoder and s register wiped");
        $fwrite(tr, "BOOT chip=A ok=1 s=%h rsel=%h id=%h kauth=%h kdata=%h", sA_peek,
                rA_peek, idA2, dutA.u_core.k_auth, dutA.u_core.k_data);
        tr_helper(0); $fwrite(tr, "\n");

        $display("== 4. authentication (challenge -> response)");
        wr128(0, R_NONCE, 128'h0123456789abcdef_fedcba9876543210);
        cmd(0, OP_AUTH, e); rd128(0, R_TAG, r1); check(e == 0 && r1 != 0, "AUTH -> response");
        tester.mac(dutA.u_core.k_auth, 128'h0123456789abcdef_fedcba9876543210, 8'h41, tg);
        check(tg == r1, "response = Ascon-AEAD128 tag (K_auth, challenge, 'A') [independent engine]");
        $fwrite(tr, "AUTH chip=A key=%h nonce=%h tag=%h\n", dutA.u_core.k_auth, 128'h0123456789abcdef_fedcba9876543210, r1);
        cmd(0, OP_AUTH, e); rd128(0, R_TAG, r1b); check(r1b == r1, "same challenge -> same response");
        wr128(0, R_NONCE, 128'h1111);
        cmd(0, OP_AUTH, e); rd128(0, R_TAG, r2); check(r2 != r1, "different challenge -> different response");

        $display("== 5. encryption / decryption / hash / random");
        for (j = 0; j < 4; j = j + 1) begin
            fill_rand(ad_b, (j * 7) % 40); fill_rand(pt_b, (j * 23) % 70 + (j == 0 ? 0 : 1));
            nn = {$random(seed), $random(seed), $random(seed), $random(seed)};
            aead(0, 0, 0, nn, (j * 7) % 40,
                 (j * 23) % 70 + (j == 0 ? 0 : 1), 128'd0, tg, ok);
            wait_idle(0); rd128(0, R_TAG, tg);
            $fwrite(tr, "ENC key=%h nonce=%h", dutA.u_core.k_data, nn);
            tr_bytes("ad", ad_b, (j * 7) % 40); tr_bytes("pt", pt_b, (j * 23) % 70 + (j == 0 ? 0 : 1));
            tr_bytes("ct", ct_b, (j * 23) % 70 + (j == 0 ? 0 : 1)); $fwrite(tr, " tag=%h\n", tg);
            aead(0, 1, 0, nn, (j * 7) % 40, (j * 23) % 70 + (j == 0 ? 0 : 1), tg, tg2, ok);
            wait_idle(0); rd(0, R_STATUS, st);
            check(st[ST_TAGOK] && pt2_b == pt_b, "DEC of own ciphertext -> tag OK, plaintext restored");
            aead(0, 1, 0, nn, (j * 7) % 40, (j * 23) % 70 + (j == 0 ? 0 : 1), tg ^ 128'h1, tg2, ok);
            wait_idle(0); rd(0, R_STATUS, st); rd128(0, R_TAG, tg2);
            check(!st[ST_TAGOK] && tg2 == 0, "DEC with forged tag -> rejected, computed tag hidden");
        end
        fill_rand(pt_b, 37); hash_msg(0, 37, dg);
        $fwrite(tr, "HASH"); tr_bytes("msg", pt_b, 37); $fwrite(tr, " digest=%h\n", dg);
        check(dg != 0, "HASH of 37-byte message");
        cmd(0, OP_RAND, e); rd256(0, R_RES, rnd1);
        $fwrite(tr, "RAND words=%h res=%h\n", twords, rnd1);
        cmd(0, OP_RAND, e); rd256(0, R_RES, rnd2);
        check(e == 0 && rnd1 != rnd2 && rnd1 != 0, "RAND twice -> two different 256-bit values");

        $display("== 6. session key (server link without exporting the master key)");
        wr128(0, R_NONCE, 128'h5e55);
        cmd(0, OP_SESSION, e); rd128(0, R_TAG, tg); rd(0, R_STATUS, st);
        check(e == 0 && st[ST_SESS] && tg == 0, "SESSION in the field -> key set internally, NOT exported");
        facA = 1; repeat (4) @(negedge clk);
        cmd(0, OP_SESSION, e); rd128(0, R_TAG, ksessA);
        check(ksessA == dutA.u_core.k_sess && ksessA != 0, "SESSION in factory mode -> exported for the server's table");
        facA = 0; repeat (4) @(negedge clk);
        $fwrite(tr, "SESSION key=%h nonce=%h ksess=%h\n", dutA.u_core.k_auth, 128'h5e55, ksessA);
        fill_rand(ad_b, 5); fill_rand(pt_b, 20);
        aead(0, 0, 1, 128'h77, 5, 20, 128'd0, tg, ok); wait_idle(0); rd128(0, R_TAG, tg);
        $fwrite(tr, "ENC key=%h nonce=%h", ksessA, 128'h77); tr_bytes("ad", ad_b, 5); tr_bytes("pt", pt_b, 20);
        tr_bytes("ct", ct_b, 20); $fwrite(tr, " tag=%h\n", tg);
        check(tg != 0, "ENC with the session key (ksel = 1)");

        $display("== 7. robustness of the PUF key");
        power_cycle(0); write_helper(0, 0);
        cmd(0, OP_BOOT, e); rd128(0, R_ID, idA2); check(e == 0 && idA2 == idA, "second power-up: same ID (jitter only)");
        wr(0, R_SENSCFG, 32'h0); // sensor off while we jump temperature in one step
        for (i = 20; i <= 80; i = i + 20) begin
            ro_env.dT = i; power_cycle(0); write_helper(0, 0); wr(0, R_SENSCFG, 32'h0);
            cmd(0, OP_BOOT, e); rd(0, R_ERR, v);
            if (e == 0) begin
                wr128(0, R_NONCE, 128'h0123456789abcdef_fedcba9876543210);
                cmd(0, OP_AUTH, e); rd128(0, R_TAG, r1x);
                $display("        dT = +%0d C: BOOT ok, %0d bit(s) corrected, AUTH same = %0d", i, v[15:8], r1x == r1);
                check(r1x == r1, "BOOT ok -> identical key (never a wrong key)");
            end else begin
                $display("        dT = +%0d C: BOOT refused with error %0d (clean failure)", i, e);
                check(e == 9 && i > 40, "beyond the range -> E_ID_MISMATCH, no wrong key (must work up to +40 C)");
            end
        end
        ro_env.dT = 0.0;

        $display("== 8. tampered helper data");
        power_cycle(0);
        helperA[1 + 16] = helperA[1 + 16] ^ 32'h4; write_helper(0, 0);       // 1 data bit of W (codeword position 3)
        cmd(0, OP_BOOT, e); rd128(0, R_ID, idA2); check(e == 0 && idA2 == idA, "1 flipped bit in W -> corrected by ECC");
        helperA[1 + 16] = helperA[1 + 16] ^ 32'h4;
        helperA[1 + 16] = helperA[1 + 16] ^ 32'h0000FFFF; write_helper(0, 0);   // 16 bits of W
        cmd(0, OP_BOOT, e); rd128(0, R_ID, idA2); rd(0, R_ERR, v);
        check(e == 0 && idA2 == idA && v[15:8] >= 16, "16 flipped bits in W -> all corrected by BCH (t = 18)");
        helperA[1 + 16] = helperA[1 + 16] ^ 32'h0000FFFF;
        helperA[1 + 16] = helperA[1 + 16] ^ 32'hFFFFFFFF;                    // 40 bits of W
        helperA[2 + 16] = helperA[2 + 16] ^ 32'h000000FF; write_helper(0, 0);
        s_seen = 1'b0; s_watch = 1'b1;
        cmd(0, OP_BOOT, e); rd(0, R_STATUS, st);
        s_watch = 1'b0;
        check(e == 9 && !st[ST_KEY], "40 flipped bits in W -> uncorrectable -> E_ID_MISMATCH, no key");
        check(!s_seen, "decoder failure: the wrong secret never enters the key path (s stays 0)");
        helperA[1 + 16] = helperA[1 + 16] ^ 32'hFFFFFFFF;
        helperA[2 + 16] = helperA[2 + 16] ^ 32'h000000FF;
        helperA[1] = helperA[1] ^ 32'h10; write_helper(0, 0);               // mask bit
        cmd(0, OP_BOOT, e); check(e == 9 || e == 8, "flipped mask bit -> refused");
        helperA[1] = helperA[1] ^ 32'h10;
        helperA[HWORDS-1] = helperA[HWORDS-1] ^ 32'h80000000; write_helper(0, 0);   // stored ID
        cmd(0, OP_BOOT, e); check(e == 9, "modified stored ID -> E_ID_MISMATCH");
        helperA[HWORDS-1] = helperA[HWORDS-1] ^ 32'h80000000;
        helperA[0] = helperA[0] ^ 32'h2; write_helper(0, 0);                // version
        cmd(0, OP_BOOT, e); check(e == 8, "bad helper header -> E_HELPER");
        helperA[0] = helperA[0] ^ 32'h2;
        write_helper(0, 0); cmd(0, OP_BOOT, e); check(e == 0, "original helper data -> OK again");

        $display("== 9. clone test: chip B with chip A's helper data");
        rstB = 1; repeat (10) @(negedge clk);       // power chip B on
        write_helper(1, 0);
        cmd(1, OP_BOOT, e); rd(1, R_STATUS, st);
        check(e == 9 && !st[ST_KEY], "chip B cannot reproduce chip A's key (E_ID_MISMATCH)");
        hdAB = 0; for (i = 0; i < 255; i = i + 1) hdAB = hdAB + (rA_peek[i] != rB_peek[i]);
        facB = 1; repeat (4) @(negedge clk);
        calibrate(1, thrB); wr(1, R_PUFCFG, {thrB, WIN});
        cmd(1, OP_ENROLL, e); rd128(1, R_ID, idB); read_helper(1);
        facB = 0; repeat (4) @(negedge clk);
        $fwrite(tr, "ENROLL chip=B s=%h rsel=%h id=%h kdbg=%h kauth=%h kdata=%h", sB_peek, rB_peek,
                idB, dutB.u_core.k_dbg, dutB.u_core.k_auth, dutB.u_core.k_data);
        tr_helper(1); $fwrite(tr, "\n");
        check(e == 0 && idB != idA, "chip B enrolled -> different ID");
        wr128(1, R_NONCE, 128'h0123456789abcdef_fedcba9876543210);
        cmd(1, OP_AUTH, e); rd128(1, R_TAG, r1x);
        check(r1x != r1, "same challenge: chip B's response differs from chip A's");
        $fwrite(tr, "AUTH chip=B key=%h nonce=%h tag=%h\n", dutB.u_core.k_auth, 128'h0123456789abcdef_fedcba9876543210, r1x);

        $display("== 10. PUF-locked debug port");
        rd(0, R_SBASE0, v); check(v == 0, "debug register reads 0 while locked");
        cmd(0, OP_DBG_UNLOCK, e); check(e == 12, "UNLOCK without challenge -> E_NO_NONCE");
        cmd(0, OP_DBG_CHAL, e); rd128(0, R_DBGN, dn); check(e == 0 && dn != 0, "DBG_CHAL -> chip nonce");
        wr128(0, R_TAGIN, 128'hdead_beef);
        cmd(0, OP_DBG_UNLOCK, e); rd(0, R_STATUS, st);
        check(e == 11 && !st[ST_DBG], "wrong token -> E_BAD_TOKEN, still locked");
        cmd(0, OP_DBG_UNLOCK, e); check(e == 12, "nonce is single-use -> E_NO_NONCE");
        cmd(0, OP_DBG_CHAL, e); rd128(0, R_DBGN, dn);
        tester.mac(kdbgA, dn, 8'h44, tok);                    // the manufacturer's tester
        $fwrite(tr, "DBG kdbg=%h nonce=%h token=%h\n", kdbgA, dn, tok);
        wr128(0, R_TAGIN, tok);
        cmd(0, OP_DBG_UNLOCK, e); rd(0, R_STATUS, st);
        check(e == 0 && st[ST_DBG] && !st[ST_KEY], "correct token -> unlocked AND every key wiped first");
        check(ledA[2] == 1'b1, "debug LED / scan-enable gate on");
        rd(0, R_SBASE0, v); check(v != 0, "debug register readable while unlocked");
        cmd(0, OP_BOOT, e); check(e == 6, "BOOT refused while debug is open (E_DBG_ACTIVE)");
        cmd(0, OP_DBG_LOCK, e); rd(0, R_STATUS, st); check(!st[ST_DBG], "DBG_LOCK -> locked again");
        write_helper(0, 0); cmd(0, OP_BOOT, e); check(e == 0, "BOOT works again after relock");

        $display("== 11. bus never exposes keys");
        leak = 0;
        for (i = 0; i < 256; i = i + 1) begin
            rd(0, i * 4, v);
            for (j = 0; j < 4; j = j + 1)
                if (v != 0 && (v == dutA.u_core.k_auth[32*j +: 32] || v == dutA.u_core.k_data[32*j +: 32] ||
                               v == dutA.u_core.k_dbg[32*j +: 32])) leak = leak + 1;
        end
        check(leak == 0, "full register-space read: no key word ever appears");

        $display("== 12. glitch / tamper sensor");
        wr(0, R_SENSWIN, 32'd256);
        wr(0, R_SENSCFG, {16'd400, 8'd0, 4'd5, 3'd0, 1'b1});    // period 400, shift 5 (3.1 %)
        repeat (6000) @(negedge clk);
        rd(0, R_STATUS, st); check(!st[ST_TAMPER], "normal conditions -> no alarm");
        for (i = 1; i <= 30; i = i + 1) begin ro_env.dT = i; repeat (1800) @(negedge clk); end
        rd(0, R_STATUS, st); check(!st[ST_TAMPER], "slow drift 0 -> +30 C -> baseline follows, no alarm");
        power_cycle(0); write_helper(0, 0); cmd(0, OP_BOOT, e);
        check(e == 0, "BOOT at +30 C (sensor on) -> OK");
        ro_env.dT = 0.0; wr(0, R_SENSCFG, {16'd400, 8'd0, 4'd5, 3'd0, 1'b1});
        repeat (6000) @(negedge clk);
        ro_env.vdd = 0.94; repeat (3000) @(negedge clk);
        rd(0, R_STATUS, st);
        check(st[ST_TAMPER] && !st[ST_KEY], "supply -6 percent -> alarm, keys wiped");
        check(ledA[1] == 1'b1, "tamper LED on");
        ro_env.vdd = 1.0;
        cmd(0, OP_AUTH, e); check(e == 5, "commands refused while tampered (E_TAMPER)");
        cmd(0, OP_CLR_TAMPER, e); check(e == 5 || e == 3, "CLR_TAMPER without factory pin refused");
        facA = 1; repeat (4) @(negedge clk);
        cmd(0, OP_CLR_TAMPER, e); rd(0, R_STATUS, st); check(e == 0 && !st[ST_TAMPER], "factory CLR_TAMPER");
        facA = 0; repeat (4) @(negedge clk);
        // clock tampering: 100 MHz -> 125 MHz shortens the sensor window by 20 %
        repeat (6000) @(negedge clk);
        half = 4.0; repeat (4000) @(negedge clk);
        rd(0, R_STATUS, st); check(st[ST_TAMPER], "clock speed-up 100 -> 125 MHz -> alarm");
        half = 5.0;
        power_cycle(0);
        // tamper in the middle of an encryption
        write_helper(0, 0); cmd(0, OP_BOOT, e);
        wr(0, R_SENSCFG, {16'd400, 8'd0, 4'd5, 3'd0, 1'b1}); repeat (3000) @(negedge clk);
        wr128(0, R_NONCE, 128'h99); wr(0, R_CMD, {24'd0, OP_ENC});
        ro_env.vdd = 0.92; repeat (3000) @(negedge clk);
        wait_idle(0);
        check(er[7:0] == 5 && !st[ST_KEY], "attack during ENC -> operation aborted (E_TAMPER), key wiped");
        ro_env.vdd = 1.0; power_cycle(0);

        $display("== 13. entropy source failure and characterisation");
        write_helper(0, 0); cmd(0, OP_BOOT, e);
        wr(0, R_SENSCFG, 32'h0);              // dead ROs would (correctly) also trip the sensor
        ro_env.stuck = 1;
        cmd(0, OP_RAND, e); rd(0, R_STATUS, st);
        check(e == 10 && st[ST_TFAIL], "all ROs stuck -> RAND refused (E_TRNG health test)");
        ro_env.stuck = 0;
        cmd(0, OP_RAND, e); check(e == 0, "healthy source again -> RAND OK");
        facA = 1; repeat (4) @(negedge clk);
        wr(0, R_CHARIDX, {16'd1, 16'd0});
        cmd(0, OP_CHAR, e); rd(0, R_CHARA, v); rd(0, R_CHARB, v2);
        // 512-cycle window, 250 MHz model loop divided by 2 in ro_cell (v4): about 640 counts
        check(e == 0 && v > 500 && v2 > 500, "CHAR (factory): raw counts of RO pair 0/1");
        cmd(0, OP_TRNG_RAW, e); rd(0, R_TRNGRAW, v);
        check(e == 0, "TRNG_RAW (factory): 32 raw samples for entropy assessment");
        wr(0, 10'h0EC, 32'd4); cmd(0, 8'h11, e); rd(0, 10'h0EC, v);
        check(e == 0 && v[23:16] == 8'd15 && !v[24], "TRNG_CAP over AXI: 32768-word buffer, 4 words captured");
        cap_ok = 1;
        for (cap_k = 0; cap_k < 4; cap_k = cap_k + 1) begin
            wr(0, 10'h0F0, cap_k); rd(0, 10'h0F4, v);
            if (v !== dutA.u_core.g_cap.cap_mem[cap_k] || v == 32'd0) cap_ok = 0;
        end
        check(cap_ok, "CAP_IDX / CAP_DATA read the buffer back word by word");
        facA = 0; repeat (4) @(negedge clk);
        rd(0, R_CHARA, v); check(v == 0, "raw counts hidden again without factory pin");
        rd(0, 10'h0F4, v); check(v == 0, "captured TRNG samples hidden without factory pin");

        $display("== 14. command handling");
        wr(0, R_CMD, {24'd0, OP_ENC}); wr(0, R_CMD, {24'd0, OP_AUTH});
        rd(0, R_STATUS, st); check(st[ST_REJ], "command while busy -> rejected flag");
        wr(0, R_CMD, {24'd0, OP_ABORT}); wait_idle(0);
        check(er[7:0] == 14, "ABORT of an open stream -> E_ABORTED");
        cmd(0, OP_ZEROIZE, e); rd(0, R_STATUS, st); check(!st[ST_KEY], "ZEROIZE -> key gone");
        cmd(0, OP_AUTH, e); check(e == 4, "AUTH after ZEROIZE -> E_NO_KEY");

        $fclose(tr);
        $display("--------------------------------------------------------------");
        $display("chip A vs chip B (A's mask): %0d of 255 response bits differ", hdAB);
        $display("checks passed: %0d   failed: %0d", passes, fails);
        if (fails == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL");
        $display("--------------------------------------------------------------");
        $finish;
    end
endmodule
