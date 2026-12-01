//-----------------------------------------------------------------------------
// ro_meas.v
// Measurement engine shared by the PUF, the glitch sensor and the
// characterisation command: counts the rising edges of one RO (single = 1)
// or of a pair of ROs (A and B) for exactly WIN system-clock cycles.
//
// CDC scheme (safe without a clock definition on the RO nets):
//   1. select ROs while their counters are held in asynchronous clear
//   2. release clear, then enable the ROs for WIN cycles
//   3. disable the ROs, wait SETTLE cycles: the counters are now static
//   4. copy the static counts into the system domain (two register stages)
// Counters are clocked by the selected RO itself (no sampling, no aliasing).
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ro_meas #(
    parameter integer NT     = 66,
    parameter integer IW     = 7,     // index width, 2^IW >= NT
    parameter integer CW     = 20,    // counter width
    parameter integer SETTLE = 6
)(
    input  wire          clk,
    input  wire          rst_n,
    input  wire          start,
    input  wire          single,      // 1: only RO A
    input  wire [IW-1:0] idx_a,
    input  wire [IW-1:0] idx_b,
    input  wire [15:0]   win,         // window in clk cycles (>= 1)
    input  wire [NT-1:0] ro_out,
    output reg  [NT-1:0] en_vec,
    output wire          busy,
    output reg           done,        // 1-cycle pulse
    output reg  [CW-1:0] cnt_a,
    output reg  [CW-1:0] cnt_b
);
    localparam [2:0] S_IDLE = 3'd0, S_CLR = 3'd1, S_ARM = 3'd2, S_RUN = 3'd3,
                     S_SETTLE = 3'd4, S_CAP1 = 3'd5, S_CAP2 = 3'd6;

    reg [2:0]    st;
    reg [IW-1:0] sel_a, sel_b;
    reg          sgl, run, clr;
    reg [15:0]   tmr;

    assign busy = (st != S_IDLE);

    // ---------------- RO-domain counters (clocked by the selected RO)
    wire ro_a = ro_out[sel_a];
    wire ro_b = ro_out[sel_b];
    reg [CW-1:0] ca, cb;

    always @(posedge ro_a or posedge clr)
        if (clr) ca <= {CW{1'b0}}; else ca <= ca + 1'b1;

    always @(posedge ro_b or posedge clr)
        if (clr) cb <= {CW{1'b0}}; else cb <= cb + 1'b1;

    // ---------------- system-domain control
    (* ASYNC_REG = "TRUE" *) reg [CW-1:0] ca_s, cb_s;
    integer i;

    always @(posedge clk) begin
        if (!rst_n) begin
            st <= S_IDLE; sel_a <= 0; sel_b <= 0; sgl <= 1'b0; run <= 1'b0;
            clr <= 1'b1; tmr <= 16'd0; done <= 1'b0;
            cnt_a <= 0; cnt_b <= 0; ca_s <= 0; cb_s <= 0;
            en_vec <= {NT{1'b0}};
        end else begin
            done <= 1'b0;
            case (st)
            S_IDLE: if (start) begin
                sel_a <= idx_a; sel_b <= idx_b; sgl <= single;
                clr <= 1'b1; tmr <= 16'd3; st <= S_CLR;
            end
            S_CLR: begin                          // hold clear while mux settles
                if (tmr == 0) begin clr <= 1'b0; tmr <= 16'd2; st <= S_ARM; end
                else tmr <= tmr - 1'b1;
            end
            S_ARM: begin
                if (tmr == 0) begin
                    for (i = 0; i < NT; i = i + 1)
                        en_vec[i] <= (i == sel_a) || (!sgl && (i == sel_b));
                    tmr <= (win == 16'd0) ? 16'd0 : win - 1'b1;
                    st  <= S_RUN;
                end else tmr <= tmr - 1'b1;
            end
            S_RUN: begin                          // ROs enabled for exactly WIN cycles
                if (tmr == 0) begin
                    en_vec <= {NT{1'b0}};
                    tmr    <= SETTLE;
                    st     <= S_SETTLE;
                end else tmr <= tmr - 1'b1;
            end
            S_SETTLE: begin                       // last edges die out
                if (tmr == 0) st <= S_CAP1; else tmr <= tmr - 1'b1;
            end
            S_CAP1: begin ca_s <= ca; cb_s <= cb; st <= S_CAP2; end
            S_CAP2: begin
                cnt_a <= ca_s;
                cnt_b <= sgl ? {CW{1'b0}} : cb_s;
                done  <= 1'b1;
                clr   <= 1'b1;
                st    <= S_IDLE;
            end
            default: st <= S_IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
