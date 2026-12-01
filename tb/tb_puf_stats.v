//-----------------------------------------------------------------------------
// tb_puf_stats.v - PUF quality run on NCHIP simulated chips (the same
// measurement the CHAR command performs on a real board). Writes
// sim/puf_char.csv: chip, condition, pair, countA, countB.
// scripts/puf_stats.py turns it into uniformity / uniqueness / reliability.
// The physics are the behavioural model in ro_env: this validates the flow and
// the scripts, it is NOT a silicon result.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
module tb_puf_stats;
    ro_env ro_env();                       // RO physics model (simulation only); ro_cell finds it as ro_env.<knob>
    localparam NCHIP = 8, NPAIR = 256, NT = 2 * NPAIR, IW = 9;
    reg clk = 0; always #5 clk = ~clk;
    reg rst_n = 0, start = 0;
    reg [IW-1:0] ia = 0, ib = 1;
    wire [NCHIP-1:0] done;
    reg  [19:0] res_a [0:NCHIP-1];
    reg  [19:0] res_b [0:NCHIP-1];

    genvar c;
    generate
        for (c = 0; c < NCHIP; c = c + 1) begin : g_chip
            wire [NT-1:0] ro, en;
            wire bsy;
            wire [19:0] xa, xb;
            ro_array #(.NT(NT), .SIM_CHIP(100 + c)) u_a (.en(en), .ro_out(ro));
            ro_meas #(.NT(NT), .IW(IW)) u_m (.clk(clk), .rst_n(rst_n), .start(start), .single(1'b0),
                .idx_a(ia), .idx_b(ib), .win(16'd1024), .ro_out(ro), .en_vec(en), .busy(bsy),
                .done(done[c]), .cnt_a(xa), .cnt_b(xb));
            always @(posedge clk) if (done[c]) begin res_a[c] <= xa; res_b[c] <= xb; end
        end
    endgenerate

    integer fd, k, ch, cond;
    reg [8*12-1:0] cname;
    initial begin
        fd = $fopen("sim/puf_char.csv", "w");
        if (fd == 0) fd = $fopen("puf_char.csv", "w");     // Vivado xsim runs in its own folder
        $fwrite(fd, "chip,cond,pair,cntA,cntB\n");
        repeat (4) @(negedge clk); rst_n = 1;
        for (cond = 0; cond < 5; cond = cond + 1) begin
            case (cond)
                0: begin ro_env.dT = 0;  ro_env.vdd = 1.0;  cname = "ref"; end
                1: begin ro_env.dT = 0;  ro_env.vdd = 1.0;  cname = "repeat"; end
                2: begin ro_env.dT = 30; ro_env.vdd = 1.0;  cname = "t+30"; end
                3: begin ro_env.dT = 60; ro_env.vdd = 1.0;  cname = "t+60"; end
                4: begin ro_env.dT = 0;  ro_env.vdd = 0.90; cname = "vdd-10%"; end
            endcase
            for (k = 0; k < NPAIR; k = k + 1) begin
                @(negedge clk); ia = 2 * k; ib = 2 * k + 1; start = 1;
                @(negedge clk); start = 0;
                @(posedge clk); while (!done[0]) @(posedge clk);
                @(negedge clk);
                for (ch = 0; ch < NCHIP; ch = ch + 1)
                    $fwrite(fd, "%0d,%0s,%0d,%0d,%0d\n", ch, cname, k, res_a[ch], res_b[ch]);
            end
            $display("condition %0s done", cname);
        end
        $fclose(fd);
        $display("RESULT: PASS (data written)");
        $finish;
    end
endmodule
