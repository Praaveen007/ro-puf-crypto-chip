//-----------------------------------------------------------------------------
// puf_sec_spi_top.v
// Chip-level top for the ASIC (tapeout) version: SPI-only interface to the
// host microcontroller, plus status pins. The scan-enable from the test pad is
// gated by the PUF-locked debug state, so scan chains (which would expose the
// key registers) only work after a successful DBG_UNLOCK, and DBG_UNLOCK wipes
// every key first.
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module puf_sec_spi_top #(
    parameter integer N_RO     = 1024,
    parameter integer NB       = 14,
    parameter integer ECC      = 1,       // 1 = BCH(255,131), 0 = Hamming(15,11) x NB
    parameter integer UNROLL   = 1,
    parameter integer STAGES   = 3,       // RO length: NAND + (STAGES-1) buffers
    parameter integer DEF_WIN  = 1024,
    parameter integer SIM_CHIP = 0
)(
    input  wire clk,
    input  wire rst_n,
    input  wire factory_pin,     // unbonded / fused after enrollment
    input  wire sck,
    input  wire mosi,
    input  wire cs_n,
    output wire miso,
    output wire miso_oe,
    input  wire scan_en_pad,
    output wire scan_en,         // to the DFT scan controller
    output wire key_valid,
    output wire tamper,
    output wire dbg_unlocked
);
    wire        req, we, ack;
    wire [9:0]  addr;
    wire [31:0] wdata, rdata;
    wire        busy;

    spi_bridge u_spi (
        .clk(clk), .rst_n(rst_n), .sck(sck), .mosi(mosi), .cs_n(cs_n),
        .miso(miso), .miso_oe(miso_oe),
        .bus_req(req), .bus_we(we), .bus_addr(addr), .bus_wdata(wdata),
        .bus_ack(ack), .bus_rdata(rdata));

    puf_sec_core #(.N_RO(N_RO), .NB(NB), .ECC(ECC), .UNROLL(UNROLL), .STAGES(STAGES), .DEF_WIN(DEF_WIN),
                   .SIM_CHIP(SIM_CHIP)) u_core (
        .clk(clk), .rst_n(rst_n), .factory_pin(factory_pin),
        .bus_req(req), .bus_we(we), .bus_addr(addr), .bus_wdata(wdata),
        .bus_ack(ack), .bus_rdata(rdata),
        .key_valid_o(key_valid), .tamper_o(tamper), .dbg_unlocked_o(dbg_unlocked),
        .busy_o(busy));

    assign scan_en = scan_en_pad & dbg_unlocked;
endmodule

`default_nettype wire
