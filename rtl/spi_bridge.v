//-----------------------------------------------------------------------------
// spi_bridge.v
// SPI slave (mode 0: CPOL = 0, CPHA = 0, MSB first) -> register port.
// SCK, MOSI and CS_N are oversampled by the system clock, so
// f_SCK must be <= f_clk / 16 (e.g. <= 6 MHz at 100 MHz).
//
// Frame (CS_N low for the whole frame):
//   WRITE: 0x02, ADDR[15:8], ADDR[7:0], D[31:24], D[23:16], D[15:8], D[7:0], ...
//   READ : 0x03, ADDR[15:8], ADDR[7:0], then the slave returns 4 bytes per word
// The address auto-increments by 4 after every word, so one frame can move a
// whole block (e.g. 16 bytes of DIN, or the 80-byte helper data).
//-----------------------------------------------------------------------------
`timescale 1ns / 1ps
`default_nettype none

module spi_bridge (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        sck,
    input  wire        mosi,
    input  wire        cs_n,
    output reg         miso,
    output wire        miso_oe,
    // register port (hold req until ack)
    output reg         bus_req,
    output reg         bus_we,
    output reg  [9:0]  bus_addr,
    output reg  [31:0] bus_wdata,
    input  wire        bus_ack,
    input  wire [31:0] bus_rdata
);
    (* ASYNC_REG = "TRUE" *) reg [2:0] sck_s, cs_s;
    (* ASYNC_REG = "TRUE" *) reg [1:0] mosi_s;
    always @(posedge clk) begin
        sck_s  <= {sck_s[1:0], sck};
        cs_s   <= {cs_s[1:0], cs_n};
        mosi_s <= {mosi_s[0], mosi};
    end
    wire sck_rise = (sck_s[2:1] == 2'b01);
    wire sck_fall = (sck_s[2:1] == 2'b10);
    wire active   = !cs_s[1];
    assign miso_oe = active;

    localparam [2:0] P_OP = 3'd0, P_A1 = 3'd1, P_A2 = 3'd2, P_WR = 3'd3,
                     P_RD = 3'd4, P_IGN = 3'd5;
    reg [2:0]  ph;
    reg [7:0]  rx;
    reg [2:0]  nbit;
    reg [1:0]  nbyte;
    reg [15:0] addr;
    reg [31:0] tx;
    reg [5:0]  txbit;
    reg        is_read;

    always @(posedge clk) begin
        if (!rst_n || !active) begin
            ph <= P_OP; rx <= 8'd0; nbit <= 3'd0; nbyte <= 2'd0; addr <= 16'd0;
            tx <= 32'd0; txbit <= 6'd0; miso <= 1'b0; is_read <= 1'b0;
            if (!rst_n) begin bus_req <= 1'b0; bus_we <= 1'b0; bus_addr <= 10'd0; bus_wdata <= 32'd0; end
        end else begin
            // bus handshake completion
            if (bus_req && bus_ack) begin
                bus_req <= 1'b0;
                if (!bus_we) begin tx <= bus_rdata; txbit <= 6'd0; end
                addr <= addr + 16'd4;
            end

            if (sck_fall) begin                    // present next MISO bit
                if (ph == P_RD) begin
                    miso <= tx[31];
                    tx   <= {tx[30:0], 1'b0};
                end else miso <= 1'b0;
            end

            if (sck_rise) begin                    // sample MOSI
                rx   <= {rx[6:0], mosi_s[1]};
                nbit <= nbit + 1'b1;
                if (ph == P_RD) begin
                    txbit <= txbit + 1'b1;
                    if (txbit == 6'd31) begin      // word sent: fetch the next one
                        bus_req <= 1'b1; bus_we <= 1'b0; bus_addr <= addr[9:0];
                    end
                end
                if (nbit == 3'd7) begin            // byte complete
                    case (ph)
                    P_OP: begin
                        if ({rx[6:0], mosi_s[1]} == 8'h02)      begin ph <= P_A1; is_read <= 1'b0; end
                        else if ({rx[6:0], mosi_s[1]} == 8'h03) begin ph <= P_A1; is_read <= 1'b1; end
                        else ph <= P_IGN;
                    end
                    P_A1: begin addr[15:8] <= {rx[6:0], mosi_s[1]}; ph <= P_A2; end
                    P_A2: begin
                        addr[7:0] <= {rx[6:0], mosi_s[1]};
                        if (is_read) begin
                            ph <= P_RD;
                            bus_req <= 1'b1; bus_we <= 1'b0;
                            bus_addr <= {addr[9:8], rx[6:0], mosi_s[1]};
                        end else begin
                            ph <= P_WR; nbyte <= 2'd0;
                        end
                    end
                    P_WR: begin
                        bus_wdata <= {bus_wdata[23:0], rx[6:0], mosi_s[1]};
                        nbyte <= nbyte + 1'b1;
                        if (nbyte == 2'd3) begin
                            bus_req <= 1'b1; bus_we <= 1'b1; bus_addr <= addr[9:0];
                        end
                    end
                    default: ;
                    endcase
                end
            end
        end
    end
endmodule

`default_nettype wire
