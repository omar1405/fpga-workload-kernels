// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// graph_top
//   A graph kernel (bfs or dijkstra) with its memory: one single-port RAM of
//   2^AW words. While the kernel is idle a host port reaches the same RAM, to
//   load the graph and to read the result. The tap outputs show every access
//   on the RAM port, for a trace recorder or a logic analyzer.
//
//   Parameters
//     KERNEL     0: bfs.  1: dijkstra.
//     AW, DW     as in the kernel.
//     INIT_FILE  optional $readmemh image of the RAM ("" = none).
//
//   The host port has the timing of the RAM: host_rdata is valid in the clock
//   after host_en. It is ignored while `busy` is high.
//
//   Author : Omar Elsayed, 2026.
// -----------------------------------------------------------------------------
`default_nettype none

module graph_top #(
    parameter integer KERNEL    = 0,
    parameter integer AW        = 12,
    parameter integer DW        = 32,
    parameter         INIT_FILE = ""
) (
    input  wire            clk,
    input  wire            rst,
    input  wire            start,
    input  wire [AW-1:0]   n_nodes,
    input  wire [AW-1:0]   src,
    input  wire [AW-1:0]   row_base,
    input  wire [AW-1:0]   col_base,
    input  wire [AW-1:0]   wgt_base,     // dijkstra only
    input  wire [AW-1:0]   out_base,
    input  wire [AW-1:0]   work_base,    // queue (bfs) or heap (dijkstra)
    input  wire [AW-1:0]   vis_base,     // bfs only
    output wire            busy,
    output wire            done,
    output wire [31:0]     cycles,
    // host port, used while the kernel is idle
    input  wire            host_en,
    input  wire            host_we,
    input  wire [AW-1:0]   host_addr,
    input  wire [DW-1:0]   host_wdata,
    output wire [DW-1:0]   host_rdata,
    // tap of the RAM port
    output wire            tap_en,
    output wire            tap_we,
    output wire [AW-1:0]   tap_addr,
    output wire [DW-1:0]   tap_wdata,
    output wire [DW-1:0]   tap_rdata
);
    wire            k_en, k_we;
    wire [AW-1:0]   k_addr;
    wire [DW-1:0]   k_wdata;
    wire [DW-1:0]   rdata;

    generate
        if (KERNEL == 0) begin : g_bfs
            bfs #(.AW(AW), .DW(DW)) u_kernel (
                .clk(clk), .rst(rst), .start(start),
                .n_nodes(n_nodes), .src(src), .row_base(row_base), .col_base(col_base),
                .out_base(out_base), .queue_base(work_base), .vis_base(vis_base),
                .busy(busy), .done(done), .cycles(cycles),
                .mem_en(k_en), .mem_we(k_we), .mem_addr(k_addr), .mem_wdata(k_wdata), .mem_rdata(rdata)
            );
            /* verilator lint_off UNUSEDSIGNAL */
            wire [AW-1:0] unused = wgt_base;
            /* verilator lint_on UNUSEDSIGNAL */
        end else begin : g_dijkstra
            dijkstra #(.AW(AW), .DW(DW)) u_kernel (
                .clk(clk), .rst(rst), .start(start),
                .n_nodes(n_nodes), .src(src), .row_base(row_base), .col_base(col_base),
                .wgt_base(wgt_base), .out_base(out_base), .heap_base(work_base),
                .busy(busy), .done(done), .cycles(cycles),
                .mem_en(k_en), .mem_we(k_we), .mem_addr(k_addr), .mem_wdata(k_wdata), .mem_rdata(rdata)
            );
            /* verilator lint_off UNUSEDSIGNAL */
            wire [AW-1:0] unused = vis_base;
            /* verilator lint_on UNUSEDSIGNAL */
        end
    endgenerate

    assign tap_en    = busy ? k_en    : host_en;
    assign tap_we    = busy ? k_we    : host_we;
    assign tap_addr  = busy ? k_addr  : host_addr;
    assign tap_wdata = busy ? k_wdata : host_wdata;
    assign tap_rdata = rdata;
    assign host_rdata = rdata;

    sync_ram #(.AW(AW), .DW(DW), .RD_LATENCY(1), .INIT_FILE(INIT_FILE)) u_ram (
        .clk(clk), .en(tap_en), .we(tap_we), .addr(tap_addr), .wdata(tap_wdata), .rdata(rdata)
    );
endmodule

`default_nettype wire
