// Unit test of ro_array + ro_meas with the behavioural RO model:
//  - counts match the model frequency (window accuracy)
//  - repeated measurements of a pair agree (low noise), single mode works
//  - ROs are switched off after every measurement
//  - temperature changes pair differences only slightly, supply changes all
//    ROs together (common mode) -> pair comparison is robust, absolute count
//    (sensor) is not
`timescale 1ns / 1ps
module tb_ro_meas;
    ro_env ro_env();                       // RO physics model (simulation only); ro_cell finds it as ro_env.<knob>
    localparam NT = 34, IW = 6, CW = 20;
    reg clk = 0; always #5 clk = ~clk;
    reg rst_n = 0;
    reg start = 0, single = 0;
    reg [IW-1:0] ia = 0, ib = 1;
    reg [15:0] win = 1024;
    wire [NT-1:0] ro_out, en;
    wire busy, done;
    wire [CW-1:0] ca, cb;

    ro_array #(.NT(NT), .SIM_CHIP(3)) u_arr (.en(en), .ro_out(ro_out));
    ro_meas  #(.NT(NT), .IW(IW), .CW(CW)) u_m (
        .clk(clk), .rst_n(rst_n), .start(start), .single(single), .idx_a(ia), .idx_b(ib),
        .win(win), .ro_out(ro_out), .en_vec(en), .busy(busy), .done(done), .cnt_a(ca), .cnt_b(cb));

    integer errors = 0;
    task meas(input [IW-1:0] a, input [IW-1:0] b, input s, output integer xa, output integer xb);
        begin
            @(negedge clk); ia = a; ib = b; single = s; start = 1;
            @(negedge clk); start = 0;
            while (!done) @(posedge clk);
            xa = ca; xb = cb;
            @(negedge clk);
            if (en !== {NT{1'b0}}) begin errors = errors + 1; $display("ERR: ROs left enabled"); end
        end
    endtask

    integer a1, b1, a2, b2, k, xa, xb, maxdev, d0, d1, flips, comm;
    real expct, dev;
    initial begin
        repeat (4) @(negedge clk); rst_n = 1;
        // 1. window accuracy: count ~ win * 10ns / (2*hp) for nominal 250 MHz (+-6 sigma),
        //    halved because ro_cell divides the loop by 2 (v4, DIV2 = 1)
        expct = 1024.0 * 10.0 / (2.0 * ro_env.hp_nom_ns) / 2.0;
        maxdev = 0;
        for (k = 0; k < 16; k = k + 1) begin
            meas(2*k, 2*k+1, 0, xa, xb);
            dev = (xa - expct) / expct; if (dev < 0) dev = -dev;
            if (dev > 6 * ro_env.sigma_rel + 0.01) begin errors = errors + 1; $display("ERR count %0d far from %0f", xa, expct); end
        end
        $display("CHECK count scale: expected ~%0d counts per 1024-cycle window, last pair %0d / %0d", $rtoi(expct), xa, xb);
        // 2. repeatability
        meas(4, 5, 0, a1, b1);
        meas(4, 5, 0, a2, b2);
        if ((a1 - a2) > 2 || (a2 - a1) > 2 || (b1 - b2) > 2 || (b2 - b1) > 2) begin
            errors = errors + 1; $display("ERR repeatability %0d/%0d vs %0d/%0d", a1, b1, a2, b2);
        end
        $display("CHECK repeat: pair(4,5) %0d/%0d then %0d/%0d", a1, b1, a2, b2);
        // 3. single mode
        meas(7, 9, 1, xa, xb);
        if (xb !== 0 || xa < 100) begin errors = errors + 1; $display("ERR single mode"); end
        // 4. window scaling
        win = 256; meas(4, 5, 0, xa, xb);
        if (xa * 4 < a1 - 8 || xa * 4 > a1 + 8) begin errors = errors + 1; $display("ERR window scaling %0d vs %0d", xa, a1); end
        win = 1024;
        // 5. supply drop: all counts fall ~6 %, pair order unchanged
        meas(0, 1, 0, a1, b1);
        ro_env.vdd = 0.94;
        meas(0, 1, 0, a2, b2);
        ro_env.vdd = 1.0;
        if (!(a2 < a1 * 0.96 && ((a1 > b1) == (a2 > b2)))) begin errors = errors + 1; $display("ERR vdd effect"); end
        $display("CHECK supply -6%%: RO0 %0d -> %0d (sensor sees it), pair order kept = %0d", a1, a2, (a1 > b1) == (a2 > b2));
        // 6. temperature +40 C: count all pairs, how many comparisons flip
        flips = 0;
        for (k = 0; k < 16; k = k + 1) begin
            ro_env.dT = 0.0;  meas(2*k, 2*k+1, 0, a1, b1);
            ro_env.dT = 40.0; meas(2*k, 2*k+1, 0, a2, b2);
            if ((a1 > b1) != (a2 > b2)) flips = flips + 1;
        end
        ro_env.dT = 0.0;
        $display("CHECK temperature +40C: %0d of 16 pair bits flipped (model)", flips);
        if (errors == 0) $display("RESULT: PASS"); else $display("RESULT: FAIL (%0d)", errors);
        $finish;
    end
endmodule
