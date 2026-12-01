// Top for the driver co-simulation: the PYNQ top-level (puf_sec_axi) plus
// the RO physics model. cocotb drives the AXI port exactly like the Zynq PS.
`timescale 1ns / 1ps
module cosim_top (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        factory_sw,
    input  wire [9:0]  awaddr,  input wire awvalid, output wire awready,
    input  wire [31:0] wdata,   input wire wvalid,  output wire wready,
    output wire        bvalid,  input wire bready,
    input  wire [9:0]  araddr,  input wire arvalid, output wire arready,
    output wire [31:0] rdata,   output wire rvalid, input wire rready,
    output wire [3:0]  led
);
    ro_env ro_env ();        // instance name = scope used by ro_cell
    wire [1:0] bresp, rresp;
    wire miso;
    puf_sec_axi #(.N_RO(1024), .NB(14), .UNROLL(2), .DEF_WIN(512), .SIM_CHIP(7)) u_dut (
        .s_axi_aclk(clk), .s_axi_aresetn(rst_n),
        .s_axi_awaddr(awaddr), .s_axi_awprot(3'd0), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(4'hF), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
        .s_axi_araddr(araddr), .s_axi_arprot(3'd0), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rvalid(rvalid), .s_axi_rready(rready),
        .factory_sw(factory_sw), .spi_sck(1'b0), .spi_mosi(1'b0), .spi_miso(miso), .spi_cs_n(1'b1),
        .led(led));
endmodule
