// -----------------------------------------------------------------------------
// axis_fifo: single-clock AXI4-Stream FIFO, first-word-fall-through.
//
// The data is kept in an inferred RAM with synchronous read (ram_sdp), so the
// same code maps to LUT RAM when it is shallow and to block RAM when it is deep.
// The RAM read register is the output register of the FIFO, which keeps tdata
// registered and lets one item leave per clock.
//
// Parameters
//   DATA_W                width of tdata in bits
//   DEPTH                 number of items, a power of two, 2 or more
//   RAM_STYLE             "auto", "block" or "distributed" (ram_style attribute)
//   OUT_REG               1 adds the RAM output register (better block RAM
//                         clock-to-out, one more clock of latency)
//   PACKET_MODE           1: store and forward. A packet is released when its
//                         last beat has been written, and is discarded when
//                         that beat arrives with s_drop = 1 or when the packet
//                         is longer than DEPTH beats.
//   ALMOST_FULL_THRESH    almost_full  = (count >= ALMOST_FULL_THRESH)
//   ALMOST_EMPTY_THRESH   almost_empty = (count <= ALMOST_EMPTY_THRESH)
//
// Latency from an accepted beat to m_tvalid is 2 clocks (3 with OUT_REG = 1).
// `count` is the exact number of items held, 0 to DEPTH.
// -----------------------------------------------------------------------------
`default_nettype none

module axis_fifo #(
    parameter DATA_W              = 8,
    parameter DEPTH               = 16,
    parameter RAM_STYLE           = "auto",
    parameter OUT_REG             = 0,
    parameter PACKET_MODE         = 0,
    parameter ALMOST_FULL_THRESH  = DEPTH - 1,
    parameter ALMOST_EMPTY_THRESH = 1
) (
    input  wire                     clk,
    input  wire                     rst,

    input  wire [DATA_W-1:0]        s_tdata,
    input  wire                     s_tlast,
    input  wire                     s_tvalid,
    output wire                     s_tready,
    input  wire                     s_drop,       // packet mode: with s_tlast, discard the packet

    output wire [DATA_W-1:0]        m_tdata,
    output wire                     m_tlast,
    output wire                     m_tvalid,
    input  wire                     m_tready,

    output wire [$clog2(DEPTH):0]   count,
    output wire                     almost_full,
    output wire                     almost_empty,
    output wire                     pkt_dropped
);

    localparam ADDR_W = $clog2(DEPTH);

    wire              ram_we;
    wire [ADDR_W-1:0] ram_waddr;
    wire              ram_re;
    wire              ram_regce;
    wire [ADDR_W-1:0] ram_raddr;
    wire              ram_empty;

    sync_fifo_ctrl #(
        .ADDR_W              (ADDR_W),
        .PACKET_MODE         (PACKET_MODE),
        .ALMOST_FULL_THRESH  (ALMOST_FULL_THRESH),
        .ALMOST_EMPTY_THRESH (ALMOST_EMPTY_THRESH)
    ) u_ctrl (
        .clk          (clk),
        .rst          (rst),
        .wr_valid     (s_tvalid),
        .wr_last      (s_tlast),
        .wr_drop      (s_drop),
        .wr_ready     (s_tready),
        .ram_we       (ram_we),
        .ram_waddr    (ram_waddr),
        .ram_re       (ram_re),
        .ram_raddr    (ram_raddr),
        .ram_empty    (ram_empty),
        .out_xfer     (m_tvalid && m_tready),
        .count        (count),
        .almost_full  (almost_full),
        .almost_empty (almost_empty),
        .pkt_dropped  (pkt_dropped)
    );

    // Read and write never use the same address on the same clock, so the
    // read-during-write behaviour of the memory does not matter (RDW_MODE 2).
    ram_sdp #(
        .DATA_W    (DATA_W + 1),
        .ADDR_W    (ADDR_W),
        .BYTE_W    (DATA_W + 1),
        .OUT_REG   (OUT_REG),
        .RDW_MODE  (2),
        .RAM_STYLE (RAM_STYLE)
    ) u_ram (
        .wr_clk (clk),
        .we     (ram_we),
        .waddr  (ram_waddr),
        .wdata  ({s_tlast, s_tdata}),
        .rd_clk (clk),
        .re     (ram_re),
        .regce  (ram_regce),
        .raddr  (ram_raddr),
        .rdata  ({m_tlast, m_tdata})
    );

    fifo_fwft_ctrl #(
        .OUT_REG (OUT_REG)
    ) u_fwft (
        .clk       (clk),
        .rst       (rst),
        .ram_empty (ram_empty),
        .ram_re    (ram_re),
        .ram_regce (ram_regce),
        .m_tvalid  (m_tvalid),
        .m_tready  (m_tready)
    );

endmodule

`default_nettype wire
