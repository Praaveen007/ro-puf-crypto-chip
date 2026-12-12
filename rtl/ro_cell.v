//-----------------------------------------------------------------------------
// ro_cell.v
// One ring oscillator = an enable NAND followed by (STAGES-1) buffers in a
// loop (one inversion, so it oscillates). en = 0 stops the ring.
//
// v4 (DIV2 = 1, STAGES = 3): the loop drives only its own gates and the clock
// pin of a toggle flip-flop in the same slice; out = loop / 2 comes from that
// flip-flop. Two PYNQ-Z2 boards with the v3 bitstream showed pair gaps that
// were 96 % the same on both boards: each RO's speed was set by its routing,
// including the long wire from the RO to the measurement multiplexer, which
// loaded the loop. With the divider, that wire hangs off the flip-flop, and
// vivado/ro_fixed_route.tcl makes the loop routing of every RO identical.
// Slice use on the FPGA: D6LUT = NAND, C6LUT and B6LUT = buffers,
// A6LUT = inverter of the divider, AFF = divider flip-flop.
// Counts per window are about (4/3)/2 = 2/3 of the v3 counts.
//
// Implementations, chosen at compile time:
//   SIM_RO_MODEL : behavioural model with per-chip/per-RO frequency variation,
//                  temperature/voltage dependence and jitter (Icarus only).
//   RO_SKY130    : SKY130 standard cells (ASIC flow; mark dont_touch).
//   RO_NO_RLOC   : Xilinx primitives without RLOC.
//   default      : Xilinx 7-series primitives (Vivado / PYNQ-Z2).
//-----------------------------------------------------------------------------
`timescale 1ns / 1fs
`default_nettype none

module ro_cell #(
    parameter integer STAGES   = 3,       // NAND + (STAGES-1) buffers
    parameter integer IDX      = 0,       // RO index (simulation seed)
    parameter integer SIM_CHIP = 0,       // chip id (simulation seed)
    parameter integer DIV2     = 1        // 1 = out is the loop divided by 2
)(
    input  wire en,
    output wire out
);

`ifdef SIM_RO_MODEL
    //------------------------------------------------------------ sim model
    reg     r = 1'b1;
    reg     q = 1'b0;                   // divide-by-2 flip-flop (no reset, as on the FPGA)
    always @(posedge r) q <= ~q;
    assign  out = (DIV2 != 0) ? q : r;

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
`ifdef RO_SKY130_DLY
            // delay cell: ~0.5 ns intrinsic delay, only ~14 % change from light to
            // medium load (buf_1: ~2x), so wire-load differences between ROs after
            // layout move the RO period far less
            sky130_fd_sc_hd__dlygate4sd3_1 u_buf (.A(n[k-1]), .X(n[k]));
`else
            sky130_fd_sc_hd__buf_1 u_buf (.A(n[k-1]), .X(n[k]));
`endif
        end
        if (DIV2 != 0) begin : g_div
            wire q, qn;
            // toggle flop next to the loop, cleared while en = 0
            sky130_fd_sc_hd__dfrbp_1 u_div (.CLK(n[0]), .D(qn), .RESET_B(en), .Q(q), .Q_N(qn));
            assign out = q;
        end else begin : g_nodiv
            assign out = n[0];
        end
    endgenerate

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
    generate
        if (DIV2 != 0) begin : g_div
            (* DONT_TOUCH = "TRUE" *) wire q, qn;
            (* DONT_TOUCH = "TRUE" *)
            LUT1 #(.INIT(2'b01)) u_inv (.O(qn), .I0(q));               // q -> ~q
            (* DONT_TOUCH = "TRUE" *)
            FDRE #(.INIT(1'b0)) u_div (.Q(q), .C(n[0]), .CE(1'b1), .R(1'b0), .D(qn));
            assign out = q;
        end else begin : g_nodiv
            assign out = n[0];
        end
    endgenerate

`else
    //------------------------------------------------------------ Xilinx 7-series
    // All cells of one RO in one slice (RLOC + HU_SET); exact BELs, pins and
    // routing come from vivado/ro_place.tcl and vivado/ro_fixed_route.tcl.
    // If Vivado rejects RLOC, define RO_NO_RLOC instead.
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
    // divide-by-2: inverter LUT and flip-flop in the same slice; the
    // inverter output reaches the flip-flop's D input on the slice's own
    // dedicated path (A6LUT -> AFF), and the loop node drives the clock pin
    generate
        if (DIV2 != 0) begin : g_div
            (* DONT_TOUCH = "TRUE" *) wire q, qn;
            (* DONT_TOUCH = "TRUE", HU_SET = "ro", RLOC = "X0Y0" *)
            LUT1 #(.INIT(2'b01)) u_inv (.O(qn), .I0(q));               // q -> ~q
            (* DONT_TOUCH = "TRUE", HU_SET = "ro", RLOC = "X0Y0" *)
            FDRE #(.INIT(1'b0)) u_div (.Q(q), .C(n[0]), .CE(1'b1), .R(1'b0), .D(qn));
            assign out = q;
        end else begin : g_nodiv
            assign out = n[0];
        end
    endgenerate
`endif

endmodule

`default_nettype wire
