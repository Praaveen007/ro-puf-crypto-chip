// Exhaustive test of the Hamming(15,11) encoder/decoder:
// every 11-bit message x {no error, each of the 15 single-bit errors} must
// decode to the message; double errors must NOT be silently "clean"
// (they decode wrongly, which the ID check in BOOT then rejects).
`timescale 1ns / 1ps
module tb_ham1511;
    reg  [10:0] d;
    wire [14:0] c;
    reg  [14:0] e;
    wire [10:0] dd;
    wire        corr;
    ham1511_enc u_e (.d(d), .c(c));
    ham1511_dec u_d (.c(c ^ e), .d(dd), .corrected(corr));

    integer m, i, j, errors, n_single, n_double, n_double_wrong;
    initial begin
        errors = 0; n_single = 0; n_double = 0; n_double_wrong = 0;
        for (m = 0; m < 2048; m = m + 1) begin
            d = m[10:0];
            e = 15'd0; #1;
            if (dd !== d || corr !== 1'b0) begin errors = errors + 1; $display("ERR clean m=%0d", m); end
            for (i = 0; i < 15; i = i + 1) begin
                e = 15'd1 << i; #1; n_single = n_single + 1;
                if (dd !== d || corr !== 1'b1) begin
                    errors = errors + 1; $display("ERR single m=%0d bit=%0d", m, i);
                end
            end
            if (m % 64 == 0)
                for (i = 0; i < 15; i = i + 1)
                    for (j = i + 1; j < 15; j = j + 1) begin
                        e = (15'd1 << i) | (15'd1 << j); #1; n_double = n_double + 1;
                        if (dd !== d) n_double_wrong = n_double_wrong + 1;
                    end
        end
        $display("CHECK hamming: %0d clean + %0d single-error cases, %0d double-error cases (%0d decode wrong as expected)",
                 2048, n_single, n_double, n_double_wrong);
        if (errors == 0 && n_double_wrong == n_double) $display("RESULT: PASS");
        else $display("RESULT: FAIL (%0d errors)", errors);
        $finish;
    end
endmodule
