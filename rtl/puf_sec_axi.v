//-----------------------------------------------------------------------------
// puf_sec_axi.v
// PYNQ-Z2 top (add as an RTL module reference in the block design):
//   * AXI4-Lite slave  -> Zynq PS (Python driver)      [priority]
//   * SPI slave on PMOD JA -> external microcontroller
//   * SW0 = factory/enrollment enable, LEDs = key valid / tamper / debug / busy
// Both masters share one register port through a fixed-priority arbiter.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module puf_sec_axi #(
    parameter integer N_RO     = 1024,
    parameter integer NB       = 14,
    parameter integer ECC      = 1,       // 1 = BCH(255,131), 0 = Hamming(15,11) x NB
    parameter integer UNROLL   = 2,
    parameter integer DEF_WIN  = 4096,
    parameter integer DEF_THR  = 8,
    parameter integer SIM_CHIP = 0,
    parameter integer CAP_AW   = 15     // TRNG capture buffer 32768 x 32 b = 32 BRAM36 (1 M raw samples)
)(
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 s_axi_aclk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axi, ASSOCIATED_RESET s_axi_aresetn" *)
    input  wire        s_axi_aclk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 s_axi_aresetn RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input  wire        s_axi_aresetn,
    input  wire [9:0]  s_axi_awaddr,
    input  wire [2:0]  s_axi_awprot,
    input  wire        s_axi_awvalid,
    output wire        s_axi_awready,
    input  wire [31:0] s_axi_wdata,
    input  wire [3:0]  s_axi_wstrb,
    input  wire        s_axi_wvalid,
    output wire        s_axi_wready,
    output wire [1:0]  s_axi_bresp,
    output reg         s_axi_bvalid,
    input  wire        s_axi_bready,
    input  wire [9:0]  s_axi_araddr,
    input  wire [2:0]  s_axi_arprot,
    input  wire        s_axi_arvalid,
    output wire        s_axi_arready,
    output reg  [31:0] s_axi_rdata,
    output wire [1:0]  s_axi_rresp,
    output reg         s_axi_rvalid,
    input  wire        s_axi_rready,
    // board pins
    input  wire        factory_sw,       // SW0
    input  wire        spi_sck,          // JA1
    input  wire        spi_mosi,         // JA2
    output wire        spi_miso,         // JA3 (always driven: single-slave PMOD link)
    input  wire        spi_cs_n,         // JA4
    output wire [3:0]  led               // LD0 key, LD1 tamper, LD2 debug, LD3 busy
);
    wire clk = s_axi_aclk;
    wire rst_n = s_axi_aresetn;

    //------------------------------------------------ AXI4-Lite -> register port
    reg        a_req, a_we;
    reg [9:0]  a_addr;
    reg [31:0] a_wdata;
    wire       a_ack;
    wire [31:0] rdata;

    wire aw_take = s_axi_awvalid && s_axi_wvalid && !a_req && !s_axi_bvalid && !s_axi_rvalid;
    wire ar_take = s_axi_arvalid && !aw_take && !a_req && !s_axi_rvalid && !s_axi_bvalid;
    assign s_axi_awready = aw_take;
    assign s_axi_wready  = aw_take;
    assign s_axi_arready = ar_take;
    assign s_axi_bresp   = 2'b00;
    assign s_axi_rresp   = 2'b00;

    always @(posedge clk) begin
        if (!rst_n) begin
            a_req <= 1'b0; a_we <= 1'b0; a_addr <= 10'd0; a_wdata <= 32'd0;
            s_axi_bvalid <= 1'b0; s_axi_rvalid <= 1'b0; s_axi_rdata <= 32'd0;
        end else begin
            if (s_axi_bvalid && s_axi_bready) s_axi_bvalid <= 1'b0;
            if (s_axi_rvalid && s_axi_rready) s_axi_rvalid <= 1'b0;
            if (aw_take) begin
                a_req <= 1'b1; a_we <= 1'b1; a_addr <= s_axi_awaddr; a_wdata <= s_axi_wdata;
            end else if (ar_take) begin
                a_req <= 1'b1; a_we <= 1'b0; a_addr <= s_axi_araddr;
            end
            if (a_req && a_ack) begin
                a_req <= 1'b0;
                if (a_we) s_axi_bvalid <= 1'b1;
                else begin s_axi_rvalid <= 1'b1; s_axi_rdata <= rdata; end
            end
        end
    end

    //------------------------------------------------ SPI -> register port
    wire        sp_req, sp_we, sp_ack;
    wire [9:0]  sp_addr;
    wire [31:0] sp_wdata;
    wire        miso_i, miso_oe;

    spi_bridge u_spi (
        .clk(clk), .rst_n(rst_n), .sck(spi_sck), .mosi(spi_mosi), .cs_n(spi_cs_n),
        .miso(miso_i), .miso_oe(miso_oe),
        .bus_req(sp_req), .bus_we(sp_we), .bus_addr(sp_addr), .bus_wdata(sp_wdata),
        .bus_ack(sp_ack), .bus_rdata(rdata));
    assign spi_miso = miso_oe & miso_i;

    //------------------------------------------------ arbiter (AXI first)
    wire        g_axi = a_req;
    assign a_ack  = a_req;
    assign sp_ack = sp_req && !a_req;
    wire        c_req   = a_req || sp_req;
    wire        c_we    = g_axi ? a_we    : sp_we;
    wire [9:0]  c_addr  = g_axi ? a_addr  : sp_addr;
    wire [31:0] c_wdata = g_axi ? a_wdata : sp_wdata;
    wire        c_ack;

    wire key_valid, tamper, dbg_unl, busy;

    puf_sec_core #(.N_RO(N_RO), .NB(NB), .ECC(ECC), .UNROLL(UNROLL), .DEF_WIN(DEF_WIN),
                   .DEF_THR(DEF_THR), .SIM_CHIP(SIM_CHIP), .CAP_AW(CAP_AW)) u_core (
        .clk(clk), .rst_n(rst_n), .factory_pin(factory_sw),
        .bus_req(c_req), .bus_we(c_we), .bus_addr(c_addr), .bus_wdata(c_wdata),
        .bus_ack(c_ack), .bus_rdata(rdata),
        .key_valid_o(key_valid), .tamper_o(tamper), .dbg_unlocked_o(dbg_unl), .busy_o(busy));

    assign led = {busy, dbg_unl, tamper, key_valid};

    wire unused = &{1'b0, s_axi_awprot, s_axi_arprot, s_axi_wstrb, c_ack};
endmodule

`default_nettype wire
