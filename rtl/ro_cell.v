//-----------------------------------------------------------------------------
// ro_cell.v
// One ring oscillator = an enable NAND followed by (STAGES-1) buffers in a
// loop. en = 0 stops the ring with out = 1; en = 1 lets it oscillate.
//
// Three implementations, chosen at compile time:
//   SIM_RO_MODEL : behavioural model with per-chip/per-RO frequency variation,
//                  temperature/voltage dependence and jitter (Icarus only).
//   RO_SKY130    : hand-instantiated SKY130 standard cells (ASIC flow; mark
//                  them dont_touch in the flow). UNTESTED.
//   default      : Xilinx 7-series LUT primitives (Vivado / PYNQ-Z2).
//                  STAGES = 4 keeps all LUTs of one RO inside one slice
//                  (RLOC), so every RO has the same internal structure.
//                  Needs ALLOW_COMBINATORIAL_LOOPS (see vivado/puf_sec.xdc).
//-----------------------------------------------------------------------------
`timescale 1ns / 1fs
`default_nettype none

module ro_cell #(
    parameter integer STAGES   = 4,       // NAND + (STAGES-1) buffers
    parameter integer IDX      = 0,       // RO index (simulation seed)
    parameter integer SIM_CHIP = 0        // chip id (simulation seed)
)(
    input  wire en,
    output wire out
);

`ifdef SIM_RO_MODEL
    //------------------------------------------------------------ sim model
    reg     r = 1'b1;
    assign  out = r;

    real    var_rel, tc_rel, vs_rel, t_acc, hp;
    integer s, js;
    reg     inited = 1'b0;

    // murmur3 finaliser: decorrelates the seeds of neighbouring ROs/chips
    // (the Verilog LCG gives correlated draws for nearby seeds)
    function integer mix32(input integer x);
        reg [31:0] h;
        begin
            h = x;
            h = h ^ (h >> 16); h = h * 32'h85EBCA6B;
            h = h ^ (h >> 13); h = h * 32'hC2B2AE35;
            h = h ^ (h >> 16);
            mix32 = h;
        end
    endfunction

    task init_var;
        integer g;
        begin
            s  = mix32(ro_env.chip_seed ^ mix32(SIM_CHIP * 7919 + 17) ^ mix32(IDX + 104729));
            g  = $dist_normal(s, 0, 1000000);
            var_rel = ro_env.sigma_rel * g / 1.0e6;
            g  = $dist_normal(s, 0, 1000000);
            tc_rel  = ro_env.tc0 * (1.0 + ro_env.tc_spread * g / 1.0e6);
            g  = $dist_normal(s, 0, 1000000);
            vs_rel  = ro_env.vc_spread * g / 1.0e6;
            js = mix32(ro_env.jitter_seed ^ mix32(SIM_CHIP + 3) ^ mix32(IDX * 31 + 5));
            inited = 1'b1;
        end
    endtask

    task next_hp;
        integer j;
        begin
            j  = $dist_normal(js, 0, ro_env.jitter_fs);
            hp = ro_env.hp_nom_ns /
                 ((1.0 + var_rel) * (ro_env.vdd ** (1.0 + vs_rel)) * (1.0 - tc_rel * ro_env.dT))
                 + j / 1.0e6;
        end
    endtask

    always begin
        wait (en === 1'b1);
        if (!inited) init_var;
        t_acc = $realtime;
        while (en === 1'b1) begin
            next_hp;
            t_acc = t_acc + hp;
            #(t_acc - $realtime);
            if (en === 1'b1 && ro_env.stuck == 0) r = ~r;
        end
        r = 1'b1;                       // NAND output is 1 when disabled
    end

`elsif RO_SKY130
    //------------------------------------------------------------ SKY130
    wire [STAGES-1:0] n;
    sky130_fd_sc_hd__nand2_1 u_nand (.A(en), .B(n[STAGES-1]), .Y(n[0]));
    genvar k;
    generate
        for (k = 1; k < STAGES; k = k + 1) begin : g_buf
            sky130_fd_sc_hd__buf_1 u_buf (.A(n[k-1]), .X(n[k]));
        end
    endgenerate
    assign out = n[0];

`elsif RO_NO_RLOC
    //------------------------------------------------------------ Xilinx, no RLOC
    (* DONT_TOUCH = "TRUE", ALLOW_COMBINATORIAL_LOOPS = "TRUE" *)
    wire [STAGES-1:0] n;
    (* DONT_TOUCH = "TRUE" *)
    LUT2 #(.INIT(4'b0111)) u_nand (.O(n[0]), .I0(en), .I1(n[STAGES-1]));
    genvar k;
    generate
        for (k = 1; k < STAGES; k = k + 1) begin : g_buf
            (* DONT_TOUCH = "TRUE" *)
            LUT1 #(.INIT(2'b10)) u_buf (.O(n[k]), .I0(n[k-1]));
        end
    endgenerate
    assign out = n[0];

`else
    //------------------------------------------------------------ Xilinx 7-series
    // All LUTs of one RO in one slice (RLOC + HU_SET), so every RO is built
    // the same way. If Vivado rejects RLOC, define RO_NO_RLOC instead.
    (* DONT_TOUCH = "TRUE", ALLOW_COMBINATORIAL_LOOPS = "TRUE" *)
    wire [STAGES-1:0] n;

    (* DONT_TOUCH = "TRUE", HU_SET = "ro", RLOC = "X0Y0" *)
    LUT2 #(.INIT(4'b0111)) u_nand (.O(n[0]), .I0(en), .I1(n[STAGES-1]));   // NAND

    genvar k;
    generate
        for (k = 1; k < STAGES; k = k + 1) begin : g_buf
            (* DONT_TOUCH = "TRUE", HU_SET = "ro", RLOC = "X0Y0" *)
            LUT1 #(.INIT(2'b10)) u_buf (.O(n[k]), .I0(n[k-1]));             // buffer
        end
    endgenerate
    assign out = n[0];
`endif

endmodule

`default_nettype wire
