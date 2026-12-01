module sky130_fd_sc_hd__nand2_1 (input wire A, input wire B, output wire Y); assign Y = ~(A & B); endmodule
module sky130_fd_sc_hd__buf_1   (input wire A, output wire X); assign X = A; endmodule
