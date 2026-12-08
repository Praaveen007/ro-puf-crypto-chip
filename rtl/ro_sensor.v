//-----------------------------------------------------------------------------
// ro_sensor.v
// Environmental / fault-attack monitor on two dedicated ROs of the array.
// Every PERIOD cycles (when the measurement engine is free) it counts one
// sensor RO (alternating) for WIN cycles and compares with that RO's
// baseline:
//   * the first reading after arming becomes the baseline (calibration)
//   * alarm if |count - baseline| > baseline >> SHIFT  (SHIFT 5 = 3.1 %)
//   * otherwise the baseline follows slowly (baseline moves by |diff| >> TRACK
//     towards the reading, rounded towards zero in both directions), so
//     normal temperature drift does not trigger the alarm. Differences below
//     2^TRACK counts leave the baseline unchanged; with the default window
//     (1,024 cycles) this dead band is far below the alarm threshold.
//     v4: v3 used diff >>> TRACK, which rounds negative steps down and
//     positive steps to zero, so the baseline crept below the readings and
//     caused rare false alarms (seen on PYNQ-Z2 board 2).
// A count change means the RO slowed/sped up (supply or temperature
// tampering) or the system clock that sets the window was tampered with.
// Disturbances much shorter than WIN are averaged out (see README limits).
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module ro_sensor #(
    parameter integer IW    = 7,
    parameter integer CW    = 20,
    parameter integer IDX0  = 64,
    parameter integer IDX1  = 65,
    parameter integer TRACK = 4
)(
    input  wire          clk,
    input  wire          rst_n,
    input  wire          cfg_en,
    input  wire [3:0]    cfg_shift,
    input  wire [15:0]   cfg_period,
    input  wire [15:0]   cfg_win,
    input  wire          rearm,          // re-calibrate (config changed)
    input  wire          main_req,       // controller wants the RO array
    input  wire          eng_busy,       // measurement engine busy
    // engine request (valid while busy_s)
    output reg           start,
    output reg  [IW-1:0] idx,
    output wire [15:0]   win,
    input  wire          eng_done,
    input  wire [CW-1:0] eng_cnt,
    output reg           busy_s,         // sensor owns the engine
    output reg           alarm,          // 1-cycle pulse
    output reg  [CW-1:0] base0,
    output reg  [CW-1:0] base1,
    output reg  [CW-1:0] last_cnt,
    output reg  [31:0]   n_meas
);
    assign win = cfg_win;

    reg [15:0] tmr;
    reg        which;
    reg        cal0, cal1;

    wire [CW-1:0] base   = which ? base1 : base0;
    wire          cal    = which ? cal1 : cal0;
    wire          neg    = (eng_cnt < base);
    wire [CW-1:0] absd   = neg ? (base - eng_cnt) : (eng_cnt - base);
    wire [CW-1:0] thr    = base >> cfg_shift;
    // EMA step, symmetric: |diff| >> TRACK, applied towards the reading
    wire [CW-1:0] mag    = absd >> TRACK;

    always @(posedge clk) begin
        if (!rst_n) begin
            tmr <= 16'd0; which <= 1'b0; cal0 <= 1'b0; cal1 <= 1'b0;
            start <= 1'b0; idx <= IDX0; busy_s <= 1'b0; alarm <= 1'b0;
            base0 <= 0; base1 <= 0; last_cnt <= 0; n_meas <= 32'd0;
        end else begin
            start <= 1'b0;
            alarm <= 1'b0;
            if (rearm || !cfg_en) begin
                cal0 <= 1'b0; cal1 <= 1'b0; tmr <= 16'd0;
            end
            if (!busy_s) begin
                if (cfg_en && !rearm) begin
                    if (tmr != 0) tmr <= tmr - 1'b1;
                    else if (!main_req && !eng_busy) begin
                        busy_s <= 1'b1;
                        start  <= 1'b1;
                        idx    <= which ? IDX1[IW-1:0] : IDX0[IW-1:0];
                    end
                end
            end else if (eng_done) begin
                busy_s   <= 1'b0;
                last_cnt <= eng_cnt;
                n_meas   <= n_meas + 1'b1;
                tmr      <= cfg_period;
                if (!cal) begin
                    if (which) begin base1 <= eng_cnt; cal1 <= 1'b1; end
                    else       begin base0 <= eng_cnt; cal0 <= 1'b1; end
                end else if (absd > thr) begin
                    alarm <= 1'b1;
                end else begin
                    if (which) base1 <= neg ? (base1 - mag) : (base1 + mag);
                    else       base0 <= neg ? (base0 - mag) : (base0 + mag);
                end
                which <= ~which;
            end
        end
    end
endmodule

`default_nettype wire
