`timescale 1ns/1ps
module tb_bch255;
    reg clk=0, rst_n=0; always #5 clk=~clk;
    reg est=0, dst=0; reg [130:0] din; reg [254:0] rin;
    wire ebusy, edone, dbusy, ddone, dok; wire [254:0] cout; wire [130:0] dout; wire [7:0] nerr;
    bch255_enc ue(.clk(clk),.rst_n(rst_n),.start(est),.d(din),.busy(ebusy),.done(edone),.c(cout));
    bch255_dec ud(.clk(clk),.rst_n(rst_n),.start(dst),.r(rin),.busy(dbusy),.done(ddone),.ok(dok),.nerr(nerr),.d(dout));
    integer fd, rc, n=0, fail=0, efail=0, cnt_ok=0, cyc, maxcyc=0, ne;
    reg [131:0] vd, vdd; reg [255:0] vc, vr; reg [3:0] vok; reg [7:0] vn, vne;
    reg [8*512-1:0] vec;
    initial begin
        // vector file from scripts/ecc/gen_vec.py; +VEC=<path> overrides the default
        if (!$value$plusargs("VEC=%s", vec)) vec = "build/bch255_vec.txt";
        fd=$fopen(vec,"r");
        if (fd == 0) begin $display("cannot open %0s (run scripts/ecc/gen_vec.py)", vec); $display("RESULT: FAIL"); $finish; end
        repeat(3) @(posedge clk); rst_n=1;
        while (!$feof(fd)) begin
            rc=$fscanf(fd,"%h %h %h %h %h %h %h\n",vd,vc,vr,vdd,vok,vn,vne);
            if (rc==7) begin
                n=n+1;
                @(negedge clk); din=vd[130:0]; est=1; @(negedge clk); est=0;
                wait(edone); @(negedge clk);
                if (cout!==vc[254:0]) begin efail=efail+1; if (efail<4) $display("ENC MISMATCH #%0d",n); end
                rin=vr[254:0]; dst=1; cyc=0; @(negedge clk); dst=0;
                while (!ddone && cyc<20000) begin @(negedge clk); cyc=cyc+1; end
                if (cyc>maxcyc) maxcyc=cyc;
                if (dok!==vok[0] || (vok[0] && (dout!==vdd[130:0] || nerr!==vn))) begin
                    fail=fail+1; if (fail<6) $display("DEC MISMATCH #%0d ne=%0d ok=%b exp=%b nerr=%0d exp=%0d", n, vne, dok, vok[0], nerr, vn);
                end
                if (dok) cnt_ok=cnt_ok+1;
            end
        end
        $display("vectors %0d  encoder mismatches %0d  decoder mismatches %0d  decoded ok %0d  max decode cycles %0d", n, efail, fail, cnt_ok, maxcyc);
        if (efail == 0 && fail == 0 && n > 0) $display("RESULT: PASS"); else $display("RESULT: FAIL");
        $finish;
    end
endmodule
