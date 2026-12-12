// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// sdp_top
//   merge_sort or histogram with its memory: one simple dual-port RAM (a read
//   port and a write port). While the kernel is idle a host port reaches the
//   same RAM, to load the keys and to read the result. The tap outputs show
//   every access on the two RAM ports.
//
//   Parameters
//     KERNEL  0: merge_sort, RAM of 2^AW words of DW bits.
//             1: histogram of AW-bit values with DW-bit counters.
//     AW, DW  see above.
//
//   Ports used by one kernel only: n_keys and sorted_upper (merge_sort), the
//   s_* stream (histogram).
//
//   The host port has the timing of the RAM: host_rdata is valid in the clock
//   after host_en with host_we low. It is ignored while `busy` is high.
//
//   Author : Omar Elsayed, 2026.
// -----------------------------------------------------------------------------
`default_nettype none

module sdp_top #(
    parameter integer KERNEL = 0,
    parameter integer AW     = 12,
    parameter integer DW     = 32
) (
    input  wire            clk,
    input  wire            rst,
    input  wire            start,
    input  wire [AW-1:0]   n_keys,
    input  wire [AW-1:0]   s_tdata,
    input  wire            s_tvalid,
    output wire            s_tready,
    input  wire            s_tlast,
    output wire            busy,
    output wire            done,
    output wire            sorted_upper,
    output wire [31:0]     cycles,
    // host port, used while the kernel is idle
    input  wire            host_en,
    input  wire            host_we,
    input  wire [AW-1:0]   host_addr,
    input  wire [DW-1:0]   host_wdata,
    output wire [DW-1:0]   host_rdata,
    // taps of the two RAM ports
    output wire            tap_rd_en,
    output wire [AW-1:0]   tap_rd_addr,
    output wire [DW-1:0]   tap_rd_data,
    output wire            tap_wr_en,
    output wire [AW-1:0]   tap_wr_addr,
    output wire [DW-1:0]   tap_wr_data
);
    wire            k_rd_en, k_wr_en;
    wire [AW-1:0]   k_rd_addr, k_wr_addr;
    wire [DW-1:0]   k_wr_data;
    wire [DW-1:0]   rdata;

    generate
        if (KERNEL == 0) begin : g_sort
            merge_sort #(.AW(AW), .DW(DW)) u_kernel (
                .clk(clk), .rst(rst), .start(start), .n_keys(n_keys),
                .busy(busy), .done(done), .sorted_upper(sorted_upper), .cycles(cycles),
                .rd_en(k_rd_en), .rd_addr(k_rd_addr), .rd_data(rdata),
                .wr_en(k_wr_en), .wr_addr(k_wr_addr), .wr_data(k_wr_data)
            );
            assign s_tready = 1'b0;
            /* verilator lint_off UNUSEDSIGNAL */
            wire unused = &{1'b0, s_tdata, s_tvalid, s_tlast};
            /* verilator lint_on UNUSEDSIGNAL */
        end else begin : g_hist
            histogram #(.BIN_W(AW), .CNT_W(DW)) u_kernel (
                .clk(clk), .rst(rst), .start(start),
                .s_tdata(s_tdata), .s_tvalid(s_tvalid), .s_tready(s_tready), .s_tlast(s_tlast),
                .busy(busy), .done(done), .cycles(cycles),
                .rd_en(k_rd_en), .rd_addr(k_rd_addr), .rd_data(rdata),
                .wr_en(k_wr_en), .wr_addr(k_wr_addr), .wr_data(k_wr_data)
            );
            assign sorted_upper = 1'b0;
            /* verilator lint_off UNUSEDSIGNAL */
            wire unused = &{1'b0, n_keys};
            /* verilator lint_on UNUSEDSIGNAL */
        end
    endgenerate

    assign tap_rd_en   = busy ? k_rd_en   : (host_en && !host_we);
    assign tap_rd_addr = busy ? k_rd_addr : host_addr;
    assign tap_rd_data = rdata;
    assign tap_wr_en   = busy ? k_wr_en   : (host_en && host_we);
    assign tap_wr_addr = busy ? k_wr_addr : host_addr;
    assign tap_wr_data = busy ? k_wr_data : host_wdata;
    assign host_rdata  = rdata;

    // RDW_MODE 0 (old data) so that simulation never returns X; neither kernel
    // depends on the value read during a write to the same address.
    ram_sdp #(.DATA_W(DW), .ADDR_W(AW), .BYTE_W(DW), .OUT_REG(0), .RDW_MODE(0)) u_ram (
        .wr_clk(clk), .we(tap_wr_en), .waddr(tap_wr_addr), .wdata(tap_wr_data),
        .rd_clk(clk), .re(tap_rd_en), .regce(1'b1), .raddr(tap_rd_addr), .rdata(rdata)
    );
endmodule

`default_nettype wire
