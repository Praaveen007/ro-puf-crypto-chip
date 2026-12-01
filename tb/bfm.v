// Bus-functional models used by the system testbenches.
//   axi_bfm : AXI4-Lite master (what the Zynq PS does)
//   spi_bfm : SPI mode-0 master (what an external microcontroller does)
//   ref_mac : independent Ascon engine = "the tester / server" that computes
//             expected MACs and debug tokens
`timescale 1ns / 1ps

module axi_bfm (
    input  wire        clk,
    output reg  [9:0]  awaddr = 0,
    output reg         awvalid = 0,
    input  wire        awready,
    output reg  [31:0] wdata = 0,
    output reg         wvalid = 0,
    input  wire        wready,
    input  wire        bvalid,
    output reg         bready = 0,
    output reg  [9:0]  araddr = 0,
    output reg         arvalid = 0,
    input  wire        arready,
    input  wire [31:0] rdata,
    input  wire        rvalid,
    output reg         rready = 0
);
    integer n_wr = 0, n_rd = 0;
    task wr(input [9:0] a, input [31:0] d);
        begin
            @(negedge clk); awaddr = a; wdata = d; awvalid = 1; wvalid = 1;
            @(posedge clk); while (!(awready && wready)) @(posedge clk);
            @(negedge clk); awvalid = 0; wvalid = 0; bready = 1;
            @(posedge clk); while (!bvalid) @(posedge clk);
            @(negedge clk); bready = 0; n_wr = n_wr + 1;
        end
    endtask
    task rd(input [9:0] a, output [31:0] d);
        begin
            @(negedge clk); araddr = a; arvalid = 1;
            @(posedge clk); while (!arready) @(posedge clk);
            @(negedge clk); arvalid = 0; rready = 1;
            @(posedge clk); while (!rvalid) @(posedge clk);
            d = rdata;
            @(negedge clk); rready = 0; n_rd = n_rd + 1;
        end
    endtask
endmodule

module spi_bfm #(parameter real HALF_NS = 100.0) (   // 5 MHz SCK
    output reg  sck = 0,
    output reg  mosi = 0,
    output reg  cs_n = 1,
    input  wire miso
);
    task xfer(input [7:0] tx, output [7:0] rx);
        integer i;
        begin
            for (i = 7; i >= 0; i = i - 1) begin
                mosi = tx[i];
                #(HALF_NS); sck = 1; rx[i] = miso;      // both sides sample on rising edge
                #(HALF_NS); sck = 0;
            end
        end
    endtask
    task wr(input [15:0] a, input [31:0] d);
        reg [7:0] r;
        begin
            cs_n = 0; #(HALF_NS);
            xfer(8'h02, r); xfer(a[15:8], r); xfer(a[7:0], r);
            xfer(d[31:24], r); xfer(d[23:16], r); xfer(d[15:8], r); xfer(d[7:0], r);
            #(HALF_NS); cs_n = 1; #(4 * HALF_NS);
        end
    endtask
    task rd(input [15:0] a, output [31:0] d);
        reg [7:0] r;
        begin
            cs_n = 0; #(HALF_NS);
            xfer(8'h03, r); xfer(a[15:8], r); xfer(a[7:0], r);
            xfer(8'h00, r); d[31:24] = r; xfer(8'h00, r); d[23:16] = r;
            xfer(8'h00, r); d[15:8] = r;  xfer(8'h00, r); d[7:0] = r;
            #(HALF_NS); cs_n = 1; #(4 * HALF_NS);
        end
    endtask
    // burst: n consecutive words in one frame
    task rd_burst(input [15:0] a, input integer n, output [2047:0] buf_o);
        reg [7:0] r; integer w, b;
        begin
            buf_o = 0;
            cs_n = 0; #(HALF_NS);
            xfer(8'h03, r); xfer(a[15:8], r); xfer(a[7:0], r);
            for (w = 0; w < n; w = w + 1)
                for (b = 3; b >= 0; b = b - 1) begin
                    xfer(8'h00, r); buf_o[32*w + 8*b +: 8] = r;
                end
            #(HALF_NS); cs_n = 1; #(4 * HALF_NS);
        end
    endtask
    task wr_burst(input [15:0] a, input integer n, input [2047:0] buf_i);
        reg [7:0] r; integer w, b;
        begin
            cs_n = 0; #(HALF_NS);
            xfer(8'h02, r); xfer(a[15:8], r); xfer(a[7:0], r);
            for (w = 0; w < n; w = w + 1)
                for (b = 3; b >= 0; b = b - 1) xfer(buf_i[32*w + 8*b +: 8], r);
            #(HALF_NS); cs_n = 1; #(4 * HALF_NS);
        end
    endtask
endmodule

module ref_mac (input wire clk);
    reg rst_n = 0, start = 0; reg [1:0] mode = 0;
    reg [127:0] key = 0, nonce = 0, tag_in = 0;
    reg bv = 0, bt = 0, bl = 0; reg [127:0] bd = 0; reg [4:0] bb = 0;
    wire br, ov, busy, comp, done, tok, err;
    wire [127:0] od, tg; wire [4:0] ob; wire [255:0] ho;
    ascon_core #(.UNROLL(4)) u (
        .clk(clk), .rst_n(rst_n), .start(start), .mode(mode), .key(key), .nonce(nonce),
        .tag_in(tag_in), .blk_valid(bv), .blk_ready(br), .blk_type(bt), .blk_data(bd),
        .blk_bytes(bb), .blk_last(bl), .out_valid(ov), .out_data(od), .out_bytes(ob),
        .busy(busy), .computing(comp), .done(done), .tag_out(tg), .tag_ok(tok),
        .hash_out(ho), .error(err));
    initial begin repeat (3) @(posedge clk); rst_n = 1; end
    task push(input ty, input [4:0] nb, input la, input [127:0] d);
        begin
            @(negedge clk); bv = 1; bt = ty; bb = nb; bl = la; bd = d;
            @(posedge clk); while (!br) @(posedge clk);
            @(negedge clk); bv = 0;
        end
    endtask
    // tag of Ascon-AEAD128(key, nonce, AD = one byte 'dom', PT = empty)
    task mac(input [127:0] k, input [127:0] n, input [7:0] dom, output [127:0] t);
        begin
            @(negedge clk); key = k; nonce = n; mode = 0; start = 1;
            @(negedge clk); start = 0;
            push(1'b0, 5'd1, 1'b1, {120'd0, dom});
            push(1'b1, 5'd0, 1'b1, 128'd0);
            @(posedge clk); while (!done) @(posedge clk);
            t = tg;
        end
    endtask
endmodule
