//-----------------------------------------------------------------------------
// puf_sec_core.v
// PUF-keyed security engine for microcontrollers.
//
//   ring-oscillator array --+-- PUF (pair compare) --> fuzzy extractor --+
//   (one array, one         +-- TRNG (XOR sampler) --> Ascon conditioning |
//    measurement engine)    +-- sensor (2 dedicated ROs) --> tamper       |
//                                                                         v
//                     key vault (K_auth, K_data, K_dbg, K_sess) <-- Ascon-Hash256
//                                    |
//                     Ascon engine: AEAD128 / Hash256 (ascon_core.v)
//
// Fuzzy extractor (code-offset). ECC = 1 (default): BCH(255,131), t = 18
// (bch255.v); ECC = 0: Hamming(15,11) x NB (ham1511.v, FPGA v4 boards).
//   enroll : s <- TRNG (SEC bits); r <- first RAW stable PUF bits
//            (stable = |countA-countB| >= threshold, recorded in 'mask');
//            W = r XOR Enc(s)            helper data = {hdr, mask, W, ID}
//   boot   : r' measured with the same mask; s = Dec(r' XOR W); a decoder
//            failure (more than t errors) is refused like an ID mismatch
//   keys   : H2 = Ascon-Hash256(0x02 || s)            -> ID | K_dbg
//            H1 = Ascon-Hash256(0x01 || s || mask || W) -> K_auth | K_data
//            boot succeeds only if the recomputed ID equals the stored ID.
// MAC (AUTH, SESSION, debug token) = tag of Ascon-AEAD128 with nonce =
// challenge, AD = one domain byte ('A', 'S', 'D'), empty plaintext.
//
// The bus is a simple request/ack register port (see puf_sec_axi.v /
// spi_bridge.v). Register map, commands and error codes: docs/REGISTERS.md.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module puf_sec_core #(
    parameter integer N_RO      = 1024,  // PUF ROs (even); P = N_RO/2 pairs
    parameter integer NB        = 14,    // Hamming blocks (ECC = 0 only); secret = 11*NB bits
    parameter integer ECC       = 1,     // 1 = BCH(255,131) t=18, 0 = Hamming(15,11) x NB
    parameter integer STAGES    = 3,
    parameter integer K_TRNG    = 16,
    parameter integer TRNG_DIV  = 8,
    parameter integer UNROLL    = 2,
    parameter integer DEF_WIN   = 1024,
    parameter integer DEF_THR   = 8,
    parameter integer DEF_SEN   = 1,
    parameter integer DEF_SPER  = 4096,
    parameter integer DEF_SWIN  = 1024,
    parameter integer DEF_SSH   = 5,
    parameter integer SIM_CHIP  = 0,
    parameter integer CAP_AW    = 0      // TRNG capture buffer: 2^CAP_AW x 32 b (0 = none; FPGA: 15)
)(
    input  wire        clk,
    input  wire        rst_n,
    input  wire        factory_pin,      // factory/enrollment pad (1 = enabled), async
    // register port
    input  wire        bus_req,
    input  wire        bus_we,
    input  wire [9:0]  bus_addr,
    input  wire [31:0] bus_wdata,
    output wire        bus_ack,
    output reg  [31:0] bus_rdata,
    // status pins
    output wire        key_valid_o,
    output wire        tamper_o,
    output wire        dbg_unlocked_o,  // gate for scan / JTAG in the ASIC
    output wire        busy_o
);
    //==========================================================================
    // derived sizes
    //==========================================================================
    localparam integer P    = N_RO / 2;
    localparam integer NT   = N_RO + 2;                 // + 2 sensor ROs
    localparam integer IW   = $clog2(NT);
    localparam integer CW   = 20;
    localparam integer RAW  = ECC ? 255 : 15 * NB;       // response bits used
    localparam integer SEC  = ECC ? 131 : 11 * NB;       // secret bits
    localparam integer MW   = (P + 31) / 32;             // helper words: mask
    localparam integer OW   = (RAW + 31) / 32;           // helper words: offset
    localparam integer HW   = 1 + MW + OW + 4;           // helper words total
    localparam integer V1B  = 8 + SEC + P + RAW;         // H1 input bits
    localparam integer V2B  = 8 + SEC;                   // H2 input bits
    localparam integer NW1  = (V1B + 63) / 64;
    localparam integer NW2  = (V2B + 63) / 64;
    localparam [7:0]   U8   = UNROLL;
    localparam [7:0]   NB8  = ECC ? 8'hB1 : NB;         // code id in hdr / PARAMS
    localparam [15:0]  P16  = P;

    // opcodes
    localparam [7:0] OP_ENROLL = 8'h01, OP_BOOT = 8'h02, OP_AUTH = 8'h03,
                     OP_SESSION = 8'h04, OP_ENC = 8'h05, OP_DEC = 8'h06,
                     OP_HASH = 8'h07, OP_RAND = 8'h08, OP_DBG_CHAL = 8'h09,
                     OP_DBG_UNLOCK = 8'h0A, OP_DBG_LOCK = 8'h0B,
                     OP_ZEROIZE = 8'h0C, OP_CHAR = 8'h0D, OP_TRNG_RAW = 8'h0E,
                     OP_CLR_TAMPER = 8'h0F, OP_ABORT = 8'h10, OP_TRNG_CAP = 8'h11;
    // error codes
    localparam [7:0] E_OK = 8'd0, E_BUSY = 8'd1, E_BAD_CMD = 8'd2,
                     E_NOT_FACTORY = 8'd3, E_NO_KEY = 8'd4, E_TAMPER = 8'd5,
                     E_DBG_ACTIVE = 8'd6, E_FEW_STABLE = 8'd7, E_HELPER = 8'd8,
                     E_ID_MISMATCH = 8'd9, E_TRNG = 8'd10, E_BAD_TOKEN = 8'd11,
                     E_NO_NONCE = 8'd12, E_CORE = 8'd13, E_ABORTED = 8'd14;
    // main states
    localparam [4:0] S_IDLE = 5'd0, S_DISPATCH = 5'd1, S_NEXT = 5'd2,
                     S_RAND_WAIT = 5'd3, S_RAND_FEED = 5'd4, S_RAND_DONE = 5'd5,
                     S_MEAS_WAIT = 5'd6, S_MEAS_START = 5'd7, S_MEAS_RUN = 5'd8,
                     S_MEAS_END = 5'd9, S_HASH_START = 5'd10, S_HASH_FEED = 5'd11,
                     S_HASH_DONE = 5'd12, S_MAC_START = 5'd13, S_MAC_AD = 5'd14,
                     S_MAC_MSG = 5'd15, S_MAC_DONE = 5'd16, S_STREAM = 5'd17,
                     S_CHAR_WAIT = 5'd18, S_CHAR_RUN = 5'd19, S_RAW_WAIT = 5'd20,
                     S_RAW_RUN = 5'd21, S_FINISH = 5'd22, S_CAP_WAIT = 5'd23,
                     S_CAP_RUN = 5'd24, S_ECC = 5'd25;
    // random-number destinations
    localparam [1:0] RD_RES = 2'd0, RD_DBG = 2'd1, RD_SEC = 2'd2;

    //==========================================================================
    // state
    //==========================================================================
    (* ASYNC_REG = "TRUE" *) reg fac_s1, factory;
    always @(posedge clk) begin fac_s1 <= factory_pin; factory <= fac_s1; end

    reg  [4:0]   st;
    reg  [7:0]   op;
    reg          ksel;               // ENC/DEC key: 0 K_data, 1 K_sess
    reg  [3:0]   phase;
    reg  [7:0]   err;
    reg          busy, done, cmd_go, bus_err, cmd_rej;
    reg  [7:0]   op_new; reg ksel_new;
    reg  [31:0]  cycles;

    // key vault (never readable on the bus)
    reg  [127:0] k_auth, k_data, k_dbg, k_sess;
    reg          key_valid, sess_valid;
    reg  [127:0] kdbg_out;           // factory read-out right after ENROLL
    reg          kdbg_vis;

    reg          tamper, dbg_unlocked, dbg_nonce_valid, trng_failed;
    reg  [15:0]  tamper_cnt;

    // user data registers
    reg  [127:0] din, nonce, tagin, dout, tag_r, id_reg, dbgnonce;
    reg  [4:0]   out_bytes;
    reg  [255:0] res;
    reg          tag_ok;

    // configuration
    reg  [15:0]  cfg_win, cfg_thr;
    reg          sen_en;
    reg  [3:0]   sen_shift;
    reg  [15:0]  sen_period, sen_win;
    reg          sen_rearm;
    reg  [31:0]  char_idx, char_cnta, char_cntb, trng_raw;

    // helper data (written by ENROLL, or by the MCU before BOOT)
    reg  [31:0]      hdr;
    reg  [MW*32-1:0] mask_w;
    reg  [OW*32-1:0] woff_w;
    reg  [127:0]     idref;
    wire [P-1:0]     mask = mask_w[P-1:0];
    wire [RAW-1:0]   woff = woff_w[RAW-1:0];

    // fuzzy extractor working registers (wiped after use)
    reg  [SEC-1:0]   s_reg;
    reg  [RAW-1:0]   r_sel;
    reg  [15:0]      pidx;           // pair index
    reg  [15:0]      sel_cnt, stable_cnt;
    reg  [7:0]       ecc_corr;
    reg  [15:0]      win_used;
    reg              enroll_mode;

    // sequencing helpers
    reg  [1:0]   rand_dst;
    reg  [4:0]   widx;               // hash word index
    reg          hsel;               // 0 = H2, 1 = H1
    reg  [7:0]   mac_dom;
    reg          mac_kdbg;           // MAC key: 0 K_auth, 1 K_dbg
    reg          mac_dbgnonce;       // MAC nonce: 0 NONCE regs, 1 DBGNONCE
    reg          core_abort;

    // stream block buffer
    reg          blk_pending;
    reg  [127:0] blk_data_q;
    reg  [4:0]   blk_bytes_q;
    reg          blk_type_q, blk_last_q;
    reg          take_d;             // block consumed last cycle (output now stored)

    //==========================================================================
    // ring-oscillator array, measurement engine, TRNG, sensor
    //==========================================================================
    wire [NT-1:0] ro_out;
    wire [NT-1:0] en_meas;
    wire [K_TRNG-1:0] en_trng;
    wire [NT-1:0] ro_en = en_meas | {{(NT-K_TRNG){1'b0}}, en_trng};

    ro_array #(.NT(NT), .STAGES(STAGES), .SIM_CHIP(SIM_CHIP))
        u_ro (.en(ro_en), .ro_out(ro_out));

    // measurement engine with two requesters (controller, sensor)
    reg           m_start;
    reg  [IW-1:0] m_ia, m_ib;
    reg           m_single;
    wire          s_start, s_busy, s_alarm;
    wire [IW-1:0] s_idx;
    wire [15:0]   s_win;
    wire          eng_busy, eng_done;
    wire [CW-1:0] eng_a, eng_b;
    wire [CW-1:0] s_base0, s_base1, s_last;
    wire [31:0]   s_nmeas;

    ro_meas #(.NT(NT), .IW(IW), .CW(CW)) u_meas (
        .clk(clk), .rst_n(rst_n),
        .start (s_busy ? s_start : m_start),
        .single(s_busy ? 1'b1    : m_single),
        .idx_a (s_busy ? s_idx   : m_ia),
        .idx_b (s_busy ? s_idx   : m_ib),
        .win   (s_busy ? s_win   : win_used),
        .ro_out(ro_out), .en_vec(en_meas), .busy(eng_busy), .done(eng_done),
        .cnt_a(eng_a), .cnt_b(eng_b));

    wire main_req = (st == S_MEAS_WAIT) || (st == S_MEAS_START) || (st == S_MEAS_RUN) ||
                    (st == S_RAND_WAIT) || (st == S_RAND_FEED) || (st == S_RAND_DONE) ||
                    (st == S_CHAR_WAIT) || (st == S_CHAR_RUN) ||
                    (st == S_RAW_WAIT)  || (st == S_RAW_RUN) ||
                    (st == S_CAP_WAIT)  || (st == S_CAP_RUN);

    ro_sensor #(.IW(IW), .CW(CW), .IDX0(N_RO), .IDX1(N_RO + 1)) u_sens (
        .clk(clk), .rst_n(rst_n),
        .cfg_en(sen_en), .cfg_shift(sen_shift), .cfg_period(sen_period),
        .cfg_win(sen_win), .rearm(sen_rearm), .main_req(main_req),
        .eng_busy(eng_busy), .start(s_start), .idx(s_idx), .win(s_win),
        .eng_done(eng_done), .eng_cnt(eng_a), .busy_s(s_busy), .alarm(s_alarm),
        .base0(s_base0), .base1(s_base1), .last_cnt(s_last), .n_meas(s_nmeas));

    reg           trng_run;
    wire          t_word_valid, t_raw_valid, t_raw_stb, t_fail;
    wire [63:0]   t_word;
    wire [31:0]   t_raw;
    wire [1:0]    t_fail_kind;
    wire          t_take;

    ro_trng #(.K(K_TRNG), .DIV(TRNG_DIV)) u_trng (
        .clk(clk), .rst_n(rst_n), .run(trng_run), .ro_out(ro_out[K_TRNG-1:0]),
        .en_vec(en_trng), .word_valid(t_word_valid), .word(t_word),
        .word_take(t_take), .raw32(t_raw), .raw32_valid(t_raw_valid), .raw32_stb(t_raw_stb),
        .fail(t_fail), .fail_kind(t_fail_kind));

    // TRNG capture buffer (FPGA characterisation only; CAP_AW = 0 on the ASIC)
    localparam integer CAPD  = (CAP_AW > 0) ? (1 << CAP_AW) : 1;
    localparam [7:0]   CAPW8 = CAP_AW;
    reg  [15:0]  cap_len, cap_ridx, cap_wp;
    reg          cap_hfail;
    reg  [1:0]   cap_fkind;
    wire [16:0]  cap_n = (cap_len == 16'd0 || cap_len > CAPD) ? CAPD : cap_len;
    reg  [31:0]  cap_q;
    generate if (CAP_AW > 0) begin : g_cap
        (* ram_style = "block" *) reg [31:0] cap_mem [0:CAPD-1];
        always @(posedge clk) begin
            if (st == S_CAP_RUN && t_raw_stb) cap_mem[cap_wp[CAP_AW-1:0]] <= t_raw;
            cap_q <= cap_mem[cap_ridx[CAP_AW-1:0]];
        end
    end else begin : g_nocap
        always @(posedge clk) cap_q <= 32'd0;
    end endgenerate


    //==========================================================================
    // error correction (code-offset): encoder at ENROLL, decoder at BOOT
    //==========================================================================
    wire [RAW-1:0] cw_rx = r_sel ^ woff;
    reg            ecc_go;              // pulse: start the encoder / decoder
    reg            ecc_dec;             // 0 = encode s_reg, 1 = decode cw_rx
    reg            ecc_clr;             // pulse: wipe the codec's internal registers
    wire           ecc_done, ecc_ok;
    wire [RAW-1:0] enc_s;               // codeword of s_reg
    wire [SEC-1:0] dec_s;               // decoded secret
    wire [7:0]     ecc_n;               // bits (BCH) or blocks (Hamming) corrected
    generate if (ECC != 0) begin : g_bch
        wire e_busy, e_done, d_busy, d_done, d_ok;
        wire [7:0] d_n;
        bch255_enc u_enc (.clk(clk), .rst_n(rst_n && !ecc_clr), .start(ecc_go && !ecc_dec),
                          .d(s_reg), .busy(e_busy), .done(e_done), .c(enc_s));
        bch255_dec u_dec (.clk(clk), .rst_n(rst_n && !ecc_clr), .start(ecc_go && ecc_dec),
                          .r(cw_rx), .busy(d_busy), .done(d_done), .ok(d_ok), .nerr(d_n), .d(dec_s));
        assign ecc_done = e_done || d_done;
        assign ecc_ok   = ecc_dec ? d_ok : 1'b1;
        assign ecc_n    = d_n;
    end else begin : g_ham
        wire [NB-1:0] corr;
        genvar gb;
        for (gb = 0; gb < NB; gb = gb + 1) begin : g_ecc
            ham1511_enc u_enc (.d(s_reg[11*gb +: 11]), .c(enc_s[15*gb +: 15]));
            ham1511_dec u_dec (.c(cw_rx[15*gb +: 15]), .d(dec_s[11*gb +: 11]),
                               .corrected(corr[gb]));
        end
        reg [7:0] corr_cnt;
        integer ci;
        always @(*) begin
            corr_cnt = 8'd0;
            for (ci = 0; ci < NB; ci = ci + 1) corr_cnt = corr_cnt + corr[ci];
        end
        reg h_done;                     // combinational code: ready one cycle after go
        always @(posedge clk) h_done <= rst_n && ecc_go;
        assign ecc_done = h_done;
        assign ecc_ok   = 1'b1;
        assign ecc_n    = corr_cnt;
    end endgenerate

    // hash input vectors (byte 0 = domain byte, little-endian bit order)
    wire [NW1*64-1:0] v1 = {{(NW1*64-V1B){1'b0}}, woff, mask, s_reg, 8'h01};
    wire [NW2*64-1:0] v2 = {{(NW2*64-V2B){1'b0}}, s_reg, 8'h02};
    wire [63:0]       hword = hsel ? v1[64*widx +: 64] : v2[64*widx +: 64];
    wire [4:0]        hlast = hsel ? (NW1 - 1) : (NW2 - 1);

    //==========================================================================
    // Ascon engine (shared by every function)
    //==========================================================================
    reg          c_start;
    reg  [1:0]   c_mode;
    reg  [127:0] c_key, c_nonce;
    reg          c_blk_valid, c_blk_type, c_blk_last;
    reg  [127:0] c_blk_data;
    reg  [4:0]   c_blk_bytes;
    wire         c_blk_ready, c_out_valid, c_busy, c_comp, c_done, c_tag_ok, c_err;
    wire [127:0] c_out_data, c_tag;
    wire [4:0]   c_out_bytes;
    wire [255:0] c_hash;

    ascon_core #(.UNROLL(UNROLL)) u_ascon (
        .clk(clk), .rst_n(rst_n && !core_abort),
        .start(c_start), .mode(c_mode), .key(c_key), .nonce(c_nonce), .tag_in(tagin),
        .blk_valid(c_blk_valid), .blk_ready(c_blk_ready), .blk_type(c_blk_type),
        .blk_data(c_blk_data), .blk_bytes(c_blk_bytes), .blk_last(c_blk_last),
        .out_valid(c_out_valid), .out_data(c_out_data), .out_bytes(c_out_bytes),
        .busy(c_busy), .computing(c_comp), .done(c_done), .tag_out(c_tag),
        .tag_ok(c_tag_ok), .hash_out(c_hash), .error(c_err));

    // block source (combinational)
    always @(*) begin
        c_blk_valid = 1'b0; c_blk_type = 1'b1; c_blk_last = 1'b0;
        c_blk_data  = 128'd0; c_blk_bytes = 5'd0;
        case (st)
        S_STREAM: begin
            c_blk_valid = blk_pending && !take_d; c_blk_type = blk_type_q; c_blk_last = blk_last_q;
            c_blk_data  = blk_data_q;  c_blk_bytes = blk_bytes_q;
        end
        S_RAND_FEED: begin
            c_blk_valid = t_word_valid && !t_fail; c_blk_data = {64'd0, t_word};
            c_blk_bytes = 5'd8; c_blk_last = (widx == 5'd15);
        end
        S_HASH_FEED: begin
            c_blk_valid = 1'b1; c_blk_data = {64'd0, hword};
            c_blk_bytes = 5'd8; c_blk_last = (widx == hlast);
        end
        S_MAC_AD: begin
            c_blk_valid = 1'b1; c_blk_type = 1'b0; c_blk_data = {120'd0, mac_dom};
            c_blk_bytes = 5'd1; c_blk_last = 1'b1;
        end
        S_MAC_MSG: begin
            c_blk_valid = 1'b1; c_blk_type = 1'b1; c_blk_bytes = 5'd0; c_blk_last = 1'b1;
        end
        default: ;
        endcase
    end
    assign t_take = (st == S_RAND_FEED) && c_blk_valid && c_blk_ready;
    wire blk_take = c_blk_valid && c_blk_ready;

    //==========================================================================
    // bus
    //==========================================================================
    assign bus_ack = bus_req;
    wire       wr = bus_req && bus_we;
    wire [7:0] wa = bus_addr[9:2];           // word address (0..255)
    wire       priv = dbg_unlocked || factory;

    wire [31:0] status = {14'd0,
        cmd_rej,                      // [17] command rejected (busy)
        bus_err,                      // [16] bad block push
        kdbg_vis,                     // [15]
        blk_pending,                  // [14]
        dbg_nonce_valid,              // [13]
        trng_failed,                  // [12]
        sen_en,                       // [11]
        (err != E_OK),                // [10]
        factory,                      // [9]
        dbg_unlocked,                 // [8]
        tamper,                       // [7]
        (st == S_STREAM) && c_blk_ready && !blk_pending,   // [6] blk_ready
        tag_ok,                       // [5]
        sess_valid,                   // [4]
        key_valid,                    // [3]
        done,                         // [2]
        busy,                         // [1]
        1'b0};                        // [0]

    // helper word read
    wire [5:0] hk = wa[5:0];
    reg [31:0] hrd;
    always @(*) begin
        hrd = 32'd0;
        if (hk == 0) hrd = hdr;
        else if (hk <= MW) hrd = mask_w[32*(hk-1) +: 32];
        else if (hk <= MW + OW) hrd = woff_w[32*(hk-1-MW) +: 32];
        else if (hk <= MW + OW + 4) hrd = idref[32*(hk-1-MW-OW) +: 32];
    end

    always @(*) begin
        bus_rdata = 32'd0;
        if (wa >= 8'h40) bus_rdata = (wa - 8'h40 < HW) ? hrd : 32'd0;
        else case (wa)
            8'h00: bus_rdata = {23'd0, ksel, op};
            8'h01: bus_rdata = status;
            8'h02: bus_rdata = {stable_cnt, ecc_corr, err};
            8'h04, 8'h05, 8'h06, 8'h07: bus_rdata = din[32*wa[1:0] +: 32];
            8'h08, 8'h09, 8'h0A, 8'h0B: bus_rdata = nonce[32*wa[1:0] +: 32];
            8'h0C, 8'h0D, 8'h0E, 8'h0F: bus_rdata = tagin[32*wa[1:0] +: 32];
            8'h10, 8'h11, 8'h12, 8'h13: bus_rdata = dout[32*wa[1:0] +: 32];
            8'h14: bus_rdata = {27'd0, out_bytes};
            8'h15: bus_rdata = {cfg_thr, cfg_win};
            8'h16: bus_rdata = {sen_period, 8'd0, sen_shift, 3'd0, sen_en};
            8'h17: bus_rdata = {16'd0, sen_win};
            8'h18, 8'h19, 8'h1A, 8'h1B: bus_rdata = tag_r[32*wa[1:0] +: 32];
            8'h1C, 8'h1D, 8'h1E, 8'h1F,
            8'h20, 8'h21, 8'h22, 8'h23: bus_rdata = res[32*(wa-8'h1C) +: 32];
            8'h24, 8'h25, 8'h26, 8'h27: bus_rdata = id_reg[32*wa[1:0] +: 32];
            8'h28, 8'h29, 8'h2A, 8'h2B: bus_rdata = dbgnonce[32*wa[1:0] +: 32];
            8'h2C, 8'h2D, 8'h2E, 8'h2F: bus_rdata = (factory && kdbg_vis) ? kdbg_out[32*wa[1:0] +: 32] : 32'd0;
            8'h30: bus_rdata = char_idx;
            8'h31: bus_rdata = factory ? char_cnta : 32'd0;
            8'h32: bus_rdata = factory ? char_cntb : 32'd0;
            8'h33: bus_rdata = factory ? trng_raw  : 32'd0;
            8'h34: bus_rdata = priv ? {{(32-CW){1'b0}}, s_base0} : 32'd0;
            8'h35: bus_rdata = priv ? {{(32-CW){1'b0}}, s_base1} : 32'd0;
            8'h36: bus_rdata = priv ? {{(32-CW){1'b0}}, s_last}  : 32'd0;
            8'h37: bus_rdata = s_nmeas;
            8'h38: bus_rdata = cycles;
            8'h39: bus_rdata = {16'd0, tamper_cnt};
            8'h3A: bus_rdata = priv ? {8'd0, pidx[7:0], 4'd0, phase, 3'd0, st} : 32'd0;
            8'h3B: bus_rdata = {5'd0, cap_fkind, cap_hfail, CAPW8, cap_len};
            8'h3C: bus_rdata = {16'd0, cap_ridx};
            8'h3D: bus_rdata = factory ? cap_q : 32'd0;
            8'h3E: bus_rdata = {U8, NB8, P16};
            8'h3F: bus_rdata = 32'h5EC0_0001;
            default: bus_rdata = 32'd0;
        endcase
    end

    //==========================================================================
    // control
    //==========================================================================
    task wipe_keys;
        begin
            k_auth <= 128'd0; k_data <= 128'd0; k_dbg <= 128'd0; k_sess <= 128'd0;
            key_valid <= 1'b0; sess_valid <= 1'b0;
            kdbg_out <= 128'd0; kdbg_vis <= 1'b0;
            s_reg <= {SEC{1'b0}}; r_sel <= {RAW{1'b0}};
            c_key <= 128'd0;
            ecc_clr <= 1'b1;
        end
    endtask

    task finish_err(input [7:0] e);
        begin
            err <= e; st <= S_FINISH;
        end
    endtask

    integer bi;

    always @(posedge clk) begin
        if (!rst_n) begin
            st <= S_IDLE; op <= 8'd0; ksel <= 1'b0; phase <= 4'd0; err <= E_OK;
            busy <= 1'b0; done <= 1'b0; cmd_go <= 1'b0; bus_err <= 1'b0; cmd_rej <= 1'b0;
            op_new <= 8'd0; ksel_new <= 1'b0; cycles <= 32'd0;
            k_auth <= 0; k_data <= 0; k_dbg <= 0; k_sess <= 0;
            key_valid <= 1'b0; sess_valid <= 1'b0; kdbg_out <= 0; kdbg_vis <= 1'b0;
            tamper <= 1'b0; dbg_unlocked <= 1'b0; dbg_nonce_valid <= 1'b0; tamper_cnt <= 16'd0; trng_failed <= 1'b0;
            din <= 0; nonce <= 0; tagin <= 0; dout <= 0; tag_r <= 0; id_reg <= 0; dbgnonce <= 0;
            out_bytes <= 5'd0; res <= 0; tag_ok <= 1'b0;
            cfg_win <= DEF_WIN; cfg_thr <= DEF_THR;
            sen_en <= (DEF_SEN != 0); sen_shift <= DEF_SSH; sen_period <= DEF_SPER;
            sen_win <= DEF_SWIN; sen_rearm <= 1'b0;
            char_idx <= 32'd0; char_cnta <= 32'd0; char_cntb <= 32'd0; trng_raw <= 32'd0;
            cap_len <= 16'd0; cap_ridx <= 16'd0; cap_wp <= 16'd0; cap_hfail <= 1'b0; cap_fkind <= 2'd0;
            hdr <= 32'd0; mask_w <= 0; woff_w <= 0; idref <= 0;
            s_reg <= 0; r_sel <= 0; pidx <= 16'd0; sel_cnt <= 16'd0; stable_cnt <= 16'd0;
            ecc_corr <= 8'd0; win_used <= DEF_WIN; enroll_mode <= 1'b0;
            rand_dst <= RD_RES; widx <= 5'd0; hsel <= 1'b0;
            mac_dom <= 8'd0; mac_kdbg <= 1'b0; mac_dbgnonce <= 1'b0; core_abort <= 1'b0;
            blk_pending <= 1'b0; blk_data_q <= 0; blk_bytes_q <= 5'd0;
            blk_type_q <= 1'b0; blk_last_q <= 1'b0; take_d <= 1'b0;
            m_start <= 1'b0; m_ia <= 0; m_ib <= 0; m_single <= 1'b0;
            trng_run <= 1'b0; c_start <= 1'b0; c_mode <= 2'd0; c_key <= 0; c_nonce <= 0;
            ecc_go <= 1'b0; ecc_dec <= 1'b0; ecc_clr <= 1'b0;
        end else begin
            //------------------------------------------------ defaults
            m_start    <= 1'b0;
            c_start    <= 1'b0;
            core_abort <= 1'b0;
            sen_rearm  <= 1'b0;
            cmd_go     <= 1'b0;
            ecc_go     <= 1'b0;
            ecc_clr    <= 1'b0;
            if (busy) cycles <= cycles + 1'b1;
            take_d <= blk_take && (st == S_STREAM);
            if (take_d) blk_pending <= 1'b0;
            if (c_out_valid && st == S_STREAM) begin
                dout <= c_out_data; out_bytes <= c_out_bytes;
            end

            //------------------------------------------------ bus writes
            if (wr) begin
                case (wa)
                8'h00: begin
                    if (bus_wdata[7:0] == OP_ABORT) begin
                        op_new <= OP_ABORT; cmd_go <= 1'b1;
                    end else if (busy || cmd_go) begin
                        cmd_rej <= 1'b1;
                    end else begin
                        op_new <= bus_wdata[7:0]; ksel_new <= bus_wdata[8]; cmd_go <= 1'b1;
                        busy <= 1'b1; done <= 1'b0;
                    end
                end
                8'h03: begin                                       // BLK
                    if (st == S_STREAM && !blk_pending) begin
                        blk_pending <= 1'b1;
                        blk_data_q  <= din;
                        blk_bytes_q <= (bus_wdata[4:0] > 5'd16) ? 5'd16 : bus_wdata[4:0];
                        blk_type_q  <= bus_wdata[8];
                        blk_last_q  <= bus_wdata[9];
                    end else bus_err <= 1'b1;
                end
                8'h04, 8'h05, 8'h06, 8'h07: din[32*wa[1:0] +: 32]   <= bus_wdata;
                8'h08, 8'h09, 8'h0A, 8'h0B: nonce[32*wa[1:0] +: 32] <= bus_wdata;
                8'h0C, 8'h0D, 8'h0E, 8'h0F: tagin[32*wa[1:0] +: 32] <= bus_wdata;
                8'h15: if (!busy) begin cfg_win <= (bus_wdata[15:0] == 16'd0) ? 16'd1 : bus_wdata[15:0];
                                        cfg_thr <= bus_wdata[31:16]; end
                8'h16: begin
                    sen_en <= bus_wdata[0]; sen_shift <= bus_wdata[7:4];
                    sen_period <= bus_wdata[31:16]; sen_rearm <= 1'b1;
                end
                8'h17: begin sen_win <= (bus_wdata[15:0] == 16'd0) ? 16'd1 : bus_wdata[15:0];
                             sen_rearm <= 1'b1; end
                8'h30: char_idx <= bus_wdata;
                8'h3B: if (!busy) cap_len <= bus_wdata[15:0];
                8'h3C: cap_ridx <= bus_wdata[15:0];
                default: begin
                    if (wa >= 8'h40 && !busy && (wa - 8'h40) < HW) begin  // helper data
                        if (hk == 0) hdr <= bus_wdata;
                        else if (hk <= MW) mask_w[32*(hk-1) +: 32] <= bus_wdata;
                        else if (hk <= MW + OW) woff_w[32*(hk-1-MW) +: 32] <= bus_wdata;
                        else idref[32*(hk-1-MW-OW) +: 32] <= bus_wdata;
                    end
                end
                endcase
            end

            //------------------------------------------------ tamper (sensor alarm)
            if (s_alarm) begin
                tamper <= 1'b1;
                tamper_cnt <= tamper_cnt + 1'b1;
                wipe_keys;
                if (busy && st != S_FINISH) begin
                    core_abort <= 1'b1; trng_run <= 1'b0; blk_pending <= 1'b0;
                    err <= E_TAMPER; st <= S_FINISH;
                end
            end else begin
            //------------------------------------------------ main FSM
            case (st)
            //-------------------------------------------------------- idle
            S_IDLE: begin
                if (cmd_go && op_new != OP_ABORT) begin
                    op <= op_new; ksel <= ksel_new; phase <= 4'd0;
                    busy <= 1'b1; done <= 1'b0; err <= E_OK; cycles <= 32'd0;
                    bus_err <= 1'b0; cmd_rej <= 1'b0; tag_ok <= 1'b0;
                    kdbg_vis <= 1'b0; kdbg_out <= 128'd0;
                    st <= S_DISPATCH;
                end
            end

            //-------------------------------------------------------- checks + branch
            S_DISPATCH: begin
                if (tamper && op != OP_CLR_TAMPER && op != OP_ZEROIZE && op != OP_DBG_LOCK)
                    finish_err(E_TAMPER);
                else if (!factory && (op == OP_ENROLL || op == OP_CHAR ||
                                      op == OP_TRNG_RAW || op == OP_CLR_TAMPER ||
                                      op == OP_TRNG_CAP))
                    finish_err(E_NOT_FACTORY);
                else if (dbg_unlocked && (op == OP_ENROLL || op == OP_BOOT))
                    finish_err(E_DBG_ACTIVE);
                else case (op)
                OP_ENROLL: begin
                    wipe_keys; enroll_mode <= 1'b1; win_used <= cfg_win;
                    rand_dst <= RD_SEC; st <= S_RAND_WAIT;
                end
                OP_BOOT: begin
                    wipe_keys; enroll_mode <= 1'b0;
                    if (hdr[7:0] != 8'h01 || hdr[15:8] != NB8 || hdr[31:16] == 16'd0)
                        finish_err(E_HELPER);
                    else begin
                        win_used <= hdr[31:16];
                        pidx <= 16'd0; sel_cnt <= 16'd0; stable_cnt <= 16'd0;
                        st <= S_MEAS_WAIT;
                    end
                end
                OP_AUTH, OP_SESSION: begin
                    if (!key_valid) finish_err(E_NO_KEY);
                    else begin
                        mac_dom <= (op == OP_AUTH) ? 8'h41 : 8'h53;
                        mac_kdbg <= 1'b0; mac_dbgnonce <= 1'b0; st <= S_MAC_START;
                    end
                end
                OP_ENC, OP_DEC, OP_HASH: begin
                    if (op != OP_HASH && ((!ksel && !key_valid) || (ksel && !sess_valid)))
                        finish_err(E_NO_KEY);
                    else begin
                        c_start <= 1'b1;
                        c_mode  <= (op == OP_ENC) ? 2'd0 : (op == OP_DEC) ? 2'd1 : 2'd2;
                        c_key   <= ksel ? k_sess : k_data;
                        c_nonce <= nonce;
                        blk_pending <= 1'b0;
                        st <= S_STREAM;
                    end
                end
                OP_RAND:     begin rand_dst <= RD_RES; st <= S_RAND_WAIT; end
                OP_DBG_CHAL: begin rand_dst <= RD_DBG; st <= S_RAND_WAIT; end
                OP_DBG_UNLOCK: begin
                    if (!key_valid) finish_err(E_NO_KEY);
                    else if (!dbg_nonce_valid) finish_err(E_NO_NONCE);
                    else begin
                        mac_dom <= 8'h44; mac_kdbg <= 1'b1; mac_dbgnonce <= 1'b1;
                        st <= S_MAC_START;
                    end
                end
                OP_DBG_LOCK:   begin dbg_unlocked <= 1'b0; st <= S_FINISH; end
                OP_ZEROIZE:    begin wipe_keys; dbg_nonce_valid <= 1'b0; st <= S_FINISH; end
                OP_CHAR:       st <= S_CHAR_WAIT;
                OP_TRNG_RAW:   st <= S_RAW_WAIT;
                OP_TRNG_CAP: begin
                    if (CAP_AW == 0) finish_err(E_BAD_CMD);
                    else begin
                        cap_wp <= 16'd0; cap_hfail <= 1'b0; cap_fkind <= 2'd0;
                        st <= S_CAP_WAIT;
                    end
                end
                OP_CLR_TAMPER: begin tamper <= 1'b0; sen_rearm <= 1'b1; st <= S_FINISH; end
                default:       finish_err(E_BAD_CMD);
                endcase
            end

            //-------------------------------------------------------- next phase
            S_NEXT: begin
                if (op == OP_ENROLL) begin
                    case (phase)
                    4'd1: begin                                  // s ready -> measure
                        pidx <= 16'd0; sel_cnt <= 16'd0; stable_cnt <= 16'd0;
                        st <= S_MEAS_WAIT;
                    end
                    4'd2: begin                                  // encode s -> helper data
                        ecc_dec <= 1'b0; ecc_go <= 1'b1; st <= S_ECC;
                    end
                    4'd3: begin hsel <= 1'b1; st <= S_HASH_START; end   // H1
                    default: begin
                        s_reg <= {SEC{1'b0}}; key_valid <= 1'b1; kdbg_vis <= 1'b1;
                        st <= S_FINISH;
                    end
                    endcase
                end else begin                                   // OP_BOOT
                    case (phase)
                    4'd1: begin                                  // decode r' xor W
                        ecc_dec <= 1'b1; ecc_go <= 1'b1; st <= S_ECC;
                    end
                    4'd2: begin hsel <= 1'b1; st <= S_HASH_START; end   // H1
                    default: begin
                        s_reg <= {SEC{1'b0}}; key_valid <= 1'b1; st <= S_FINISH;
                    end
                    endcase
                end
            end

            //-------------------------------------------------------- error correction
            S_ECC: begin
                if (ecc_done) begin
                    ecc_clr <= 1'b1;                     // codec keeps no copy of s
                    r_sel   <= {RAW{1'b0}};
                    if (!ecc_dec) begin                  // ENROLL: helper data
                        woff_w <= {{(OW*32-RAW){1'b0}}, r_sel ^ enc_s};
                        hdr    <= {win_used, NB8, 8'h01};
                        hsel <= 1'b0; st <= S_HASH_START;        // H2
                    end else if (!ecc_ok) begin          // BOOT: too many errors
                        ecc_corr <= ecc_n;
                        wipe_keys; finish_err(E_ID_MISMATCH);
                    end else begin                       // BOOT: corrected
                        s_reg    <= dec_s;
                        ecc_corr <= ecc_n;
                        hsel <= 1'b0; st <= S_HASH_START;        // H2
                    end
                end
            end

            //-------------------------------------------------------- TRNG -> Ascon-Hash
            S_RAND_WAIT: begin
                if (!s_busy && !eng_busy) begin
                    trng_run <= 1'b1; trng_failed <= 1'b0;
                    c_start <= 1'b1; c_mode <= 2'd2;
                    widx <= 5'd0;
                    st <= S_RAND_FEED;
                end
            end
            S_RAND_FEED: begin
                if (t_fail) begin
                    trng_run <= 1'b0; core_abort <= 1'b1; trng_failed <= 1'b1; finish_err(E_TRNG);
                end else if (t_take) begin
                    widx <= widx + 1'b1;
                    if (widx == 5'd15) st <= S_RAND_DONE;
                end
            end
            S_RAND_DONE: begin
                if (c_done) begin
                    trng_run <= 1'b0;
                    case (rand_dst)
                    RD_RES: begin res <= c_hash; st <= S_FINISH; end
                    RD_DBG: begin dbgnonce <= c_hash[127:0]; dbg_nonce_valid <= 1'b1;
                                  st <= S_FINISH; end
                    default: begin s_reg <= c_hash[SEC-1:0]; phase <= 4'd1; st <= S_NEXT; end
                    endcase
                end
            end

            //-------------------------------------------------------- PUF measurement
            S_MEAS_WAIT: if (!s_busy && !eng_busy) st <= S_MEAS_START;
            S_MEAS_START: begin
                m_ia <= {pidx[IW-2:0], 1'b0};
                m_ib <= {pidx[IW-2:0], 1'b1};
                m_single <= 1'b0; m_start <= 1'b1;
                st <= S_MEAS_RUN;
            end
            S_MEAS_RUN: begin
                if (eng_done) begin : proc_pair
                    reg bit_v, stab;
                    bit_v = (eng_a > eng_b);
                    stab  = enroll_mode ? (((eng_a > eng_b) ? (eng_a - eng_b) : (eng_b - eng_a)) >= cfg_thr)
                                        : mask[pidx];
                    if (enroll_mode) mask_w[pidx] <= stab;
                    if (stab) begin
                        stable_cnt <= stable_cnt + 1'b1;
                        if (sel_cnt < RAW) begin
                            r_sel[sel_cnt] <= bit_v;
                            sel_cnt <= sel_cnt + 1'b1;
                        end
                    end
                    if (pidx == P - 1) st <= S_MEAS_END;
                    else begin pidx <= pidx + 1'b1; st <= S_MEAS_START; end
                end
            end
            S_MEAS_END: begin
                if (sel_cnt < RAW) begin
                    r_sel <= {RAW{1'b0}}; s_reg <= {SEC{1'b0}};
                    finish_err(enroll_mode ? E_FEW_STABLE : E_HELPER);
                end else begin
                    phase <= enroll_mode ? 4'd2 : 4'd1; st <= S_NEXT;
                end
            end

            //-------------------------------------------------------- internal hash
            S_HASH_START: begin
                c_start <= 1'b1; c_mode <= 2'd2; widx <= 5'd0; st <= S_HASH_FEED;
            end
            S_HASH_FEED: begin
                if (blk_take) begin
                    if (widx == hlast) st <= S_HASH_DONE;
                    else widx <= widx + 1'b1;
                end
            end
            S_HASH_DONE: begin
                if (c_done) begin
                    if (!hsel) begin                              // H2 -> ID, K_dbg
                        if (op == OP_BOOT && c_hash[127:0] != idref) begin
                            wipe_keys; finish_err(E_ID_MISMATCH);
                        end else begin
                            id_reg <= c_hash[127:0];
                            k_dbg  <= c_hash[255:128];
                            if (op == OP_ENROLL) begin
                                idref <= c_hash[127:0];
                                kdbg_out <= c_hash[255:128];
                            end
                            phase <= phase + 1'b1; st <= S_NEXT;
                        end
                    end else begin                                // H1 -> keys
                        k_auth <= c_hash[127:0];
                        k_data <= c_hash[255:128];
                        phase <= phase + 1'b1; st <= S_NEXT;
                    end
                end
            end

            //-------------------------------------------------------- MAC = AEAD tag
            S_MAC_START: begin
                c_start <= 1'b1; c_mode <= 2'd0;
                c_key   <= mac_kdbg ? k_dbg : k_auth;
                c_nonce <= mac_dbgnonce ? dbgnonce : nonce;
                st <= S_MAC_AD;
            end
            S_MAC_AD:  if (blk_take) st <= S_MAC_MSG;
            S_MAC_MSG: if (blk_take) st <= S_MAC_DONE;
            S_MAC_DONE: begin
                if (c_done) begin
                    case (op)
                    OP_AUTH: tag_r <= c_tag;
                    OP_SESSION: begin
                        k_sess <= c_tag; sess_valid <= 1'b1;
                        tag_r  <= factory ? c_tag : 128'd0;
                    end
                    default: begin                                // DBG_UNLOCK
                        dbg_nonce_valid <= 1'b0;
                        if (c_tag == tagin) begin
                            wipe_keys; dbg_unlocked <= 1'b1;
                        end else err <= E_BAD_TOKEN;
                    end
                    endcase
                    st <= S_FINISH;
                end
            end

            //-------------------------------------------------------- user stream
            S_STREAM: begin
                if (cmd_go && op_new == OP_ABORT) begin
                    core_abort <= 1'b1; blk_pending <= 1'b0; finish_err(E_ABORTED);
                end else if (c_done && !c_start) begin
                    if (c_err) err <= E_CORE;
                    case (op)
                    OP_ENC: tag_r <= c_tag;
                    OP_DEC: begin tag_ok <= c_tag_ok; tag_r <= 128'd0; end
                    default: res <= c_hash;
                    endcase
                    st <= S_FINISH;
                end
            end

            //-------------------------------------------------------- characterisation
            S_CHAR_WAIT: begin
                if (!s_busy && !eng_busy) begin
                    m_ia <= char_idx[IW-1:0]; m_ib <= char_idx[16 +: IW];
                    m_single <= char_idx[31]; win_used <= cfg_win;
                    m_start <= 1'b1; st <= S_CHAR_RUN;
                end
            end
            S_CHAR_RUN: begin
                if (eng_done) begin
                    char_cnta <= {{(32-CW){1'b0}}, eng_a};
                    char_cntb <= {{(32-CW){1'b0}}, eng_b};
                    st <= S_FINISH;
                end
            end
            S_RAW_WAIT: if (!s_busy && !eng_busy) begin trng_run <= 1'b1; st <= S_RAW_RUN; end
            S_RAW_RUN: begin
                if (t_raw_valid) begin trng_raw <= t_raw; trng_run <= 1'b0; st <= S_FINISH; end
            end
            // contiguous raw capture (fresh start: ROs restart, WARMUP discarded);
            // health failures are recorded, not acted on - this is the raw data
            // for the SP 800-90B assessment, including the restart test
            S_CAP_WAIT: if (!s_busy && !eng_busy) begin trng_run <= 1'b1; st <= S_CAP_RUN; end
            S_CAP_RUN: begin
                if (t_fail && !cap_hfail) begin cap_hfail <= 1'b1; cap_fkind <= t_fail_kind; end
                if (t_raw_stb) begin
                    cap_wp <= cap_wp + 1'b1;
                    if (cap_wp + 1'b1 >= cap_n) begin trng_run <= 1'b0; st <= S_FINISH; end
                end
            end

            //-------------------------------------------------------- finish
            S_FINISH: begin
                busy <= 1'b0; done <= 1'b1; enroll_mode <= 1'b0; st <= S_IDLE;
                c_key <= 128'd0;                          // no key copy left behind
                ecc_clr <= 1'b1;                          // nor in the ECC codec
            end
            default: st <= S_IDLE;
            endcase
            end // !s_alarm

            // an ABORT while not streaming: just acknowledge
            if (cmd_go && op_new == OP_ABORT && st != S_STREAM && !s_alarm) begin
                if (!busy) begin err <= E_OK; done <= 1'b1; end
            end
        end
    end

    assign key_valid_o    = key_valid;
    assign tamper_o       = tamper;
    assign dbg_unlocked_o = dbg_unlocked;
    assign busy_o         = busy;

    // synthesis translate_off
    initial begin
        if (N_RO % 2 != 0 || RAW > P || HW > 64 || K_TRNG > N_RO || NW1 > 31 || CAP_AW > 15 ||
            SEC > 256) begin
            $display("puf_sec_core: bad parameters (N_RO=%0d NB=%0d HW=%0d)", N_RO, NB, HW);
            $finish;
        end
    end
    // synthesis translate_on
endmodule

`default_nettype wire
