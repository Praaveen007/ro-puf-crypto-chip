//-----------------------------------------------------------------------------
// ro_test_top.v
// Small ASIC test block: 66 ring oscillators (the same ro_cell as the full
// chip, SKY130 cells with RO_SKY130) and the RO measurement engine. It goes
// through the same layout flow as the full chip in minutes instead of hours,
// so the RO-specific settings (combinational loops, don't-touch, timing) are
// tried here first.
//
// The array instance is named u_ro, as in puf_sec_core, so the same
// don't-touch pattern (".*g_ro.*") covers the RO cells in both designs.
//-----------------------------------------------------------------------------
`timescale 1ns / 1fs
`default_nettype none

module ro_test_top #(
    parameter integer NT = 66,
    parameter integer STAGES = 3,
    parameter integer IW = 7,
    parameter integer CW = 20
)(
    input  wire          clk,
    input  wire          rst_n,
    input  wire          start,
    input  wire          single,
    input  wire [IW-1:0] idx_a,
    input  wire [IW-1:0] idx_b,
    input  wire [15:0]   win,
    output wire          busy,
    output wire          done,
    output wire [CW-1:0] cnt_a,
    output wire [CW-1:0] cnt_b
);
    wire [NT-1:0] en, ro_out;

    ro_array #(.NT(NT), .STAGES(STAGES)) u_ro (.en(en), .ro_out(ro_out));

    ro_meas #(.NT(NT), .IW(IW), .CW(CW)) u_meas (
        .clk(clk), .rst_n(rst_n), .start(start), .single(single),
        .idx_a(idx_a), .idx_b(idx_b), .win(win), .ro_out(ro_out),
        .en_vec(en), .busy(busy), .done(done), .cnt_a(cnt_a), .cnt_b(cnt_b));
endmodule

`default_nettype wire
