// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// dijkstra
//   Single-source shortest paths on a graph in compressed sparse row (CSR)
//   form, with a binary min-heap as the priority queue. All data is in one
//   external memory behind a plain synchronous port:
//
//     row[0 .. V]        row[u] .. row[u+1]-1 are the edges that leave node u
//     col[0 .. E-1]      destination node of each edge
//     wgt[0 .. E-1]      weight of each edge
//     out[0 .. V-1]      written: distance of each node, all ones if not reached
//     heap[0 .. 2E+1]    written: the heap, two words per entry (key, node)
//
//   The heap has no decrease-key. A shorter distance is pushed as a new entry,
//   and an entry whose key is larger than the distance of its node is dropped
//   when it is popped. The heap therefore needs room for E + 1 entries.
//   Distances saturate at all ones, which also means "not reached".
//
//   The base address of each region is an input. Pulse `start` with the inputs
//   stable; they must stay stable while `busy` is high. `done` pulses for one
//   clock at the end, and `cycles` holds the number of clocks the run took.
//
//   Memory port: en, we, addr, wdata are registered outputs; rdata is valid in
//   the clock after the one in which en is high (read latency 1). The kernel
//   makes at most one access per clock.
//
//   Parameters
//     AW  address width. Node numbers and edge offsets must fit in AW bits.
//     DW  word width and distance width, at least AW.
//
//   Author : Omar Elsayed, 2026.
// -----------------------------------------------------------------------------
`default_nettype none

module dijkstra #(
    parameter integer AW = 12,
    parameter integer DW = 32
) (
    input  wire            clk,
    input  wire            rst,
    input  wire            start,
    input  wire [AW-1:0]   n_nodes,
    input  wire [AW-1:0]   src,
    input  wire [AW-1:0]   row_base,
    input  wire [AW-1:0]   col_base,
    input  wire [AW-1:0]   wgt_base,
    input  wire [AW-1:0]   out_base,
    input  wire [AW-1:0]   heap_base,
    output reg             busy,
    output reg             done,
    output reg  [31:0]     cycles,
    // memory port
    output reg             mem_en,
    output reg             mem_we,
    output reg  [AW-1:0]   mem_addr,
    output reg  [DW-1:0]   mem_wdata,
    input  wire [DW-1:0]   mem_rdata
);
    localparam [5:0] S_IDLE  = 6'd0,
                     S_INIT  = 6'd1,    // out[i] = all ones
                     S_SEED  = 6'd2,    // out[src] = 0, push (0, src)
                     // push (pd, pv): sift up from the new last entry
                     S_PU0   = 6'd3,
                     S_PU1   = 6'd4,    // at the root? else read key[parent]
                     S_PU2   = 6'd5,
                     S_PU3   = 6'd6,    // parent <= pd? else read node[parent]
                     S_PU4   = 6'd7,    // key[i] = key[parent]
                     S_PU5   = 6'd8,    // node[i] = node[parent]; i = parent
                     S_PUW0  = 6'd9,    // key[i] = pd
                     S_PUW1  = 6'd10,   // node[i] = pv
                     // pop the smallest entry
                     S_MAIN  = 6'd11,   // heap empty? else read key[0]
                     S_PO1   = 6'd12,   // read node[0]
                     S_PO2   = 6'd13,   // d; read key[last]
                     S_PO3   = 6'd14,   // u; read node[last]
                     S_PO4   = 6'd15,   // kl
                     S_PO5   = 6'd16,   // nl
                     // sift the last entry down from the root
                     S_SD0   = 6'd17,   // a left child? read its key
                     S_SD1   = 6'd18,   // a right child? read its key
                     S_SD2   = 6'd19,   // key of the left child
                     S_SD3   = 6'd20,   // the smaller child
                     S_SD4   = 6'd21,   // child >= kl? else read node[child]
                     S_SD5   = 6'd22,   // key[i] = key[child]
                     S_SD6   = 6'd23,   // node[i] = node[child]; i = child
                     S_SDW0  = 6'd24,   // key[i] = kl
                     S_SDW1  = 6'd25,   // node[i] = nl
                     // relax the edges of u
                     S_DU0   = 6'd26,   // read out[u]
                     S_DU1   = 6'd27,
                     S_DU2   = 6'd28,   // stale entry? else read row[u]
                     S_DU3   = 6'd29,   // read row[u+1]
                     S_DU4   = 6'd30,   // first edge
                     S_DU5   = 6'd31,   // end of the edges
                     S_EDGE  = 6'd32,   // read col[e]
                     S_ED1   = 6'd33,   // read wgt[e]
                     S_ED2   = 6'd34,   // v; read out[v]
                     S_ED3   = 6'd35,   // d + weight, saturating
                     S_ED4   = 6'd36;   // shorter? write out[v] and push

    reg [5:0]    state;
    reg [AW-1:0] idx;
    reg [AW-1:0] size;          // entries in the heap
    reg [AW-1:0] i, c;          // heap positions
    reg [DW-1:0] d, kl, kc, kp, pd, nd;
    reg [AW-1:0] u, v, pv, nl;
    reg [AW-1:0] e, e_end;
    reg          has_r;         // the left child has a sibling
    reg          ret_edge;      // after a push: back to S_EDGE (else S_MAIN)

    wire [AW-1:0] one    = {{(AW-1){1'b0}}, 1'b1};
    wire [AW-1:0] parent = (i - one) >> 1;
    wire [AW-1:0] left   = {i[AW-2:0], 1'b1};            // 2i + 1
    wire [DW:0]   sum    = {1'b0, d} + {1'b0, mem_rdata};

    // address of the key (odd = 0) or the node (odd = 1) of heap entry x
    function [AW-1:0] haddr;
        /* verilator lint_off UNUSEDSIGNAL */
        input [AW-1:0] x;
        /* verilator lint_on UNUSEDSIGNAL */
        input          odd;
        begin
            haddr = heap_base + {x[AW-2:0], odd};
        end
    endfunction

    task rd;
        input [AW-1:0] a;
        begin
            mem_en   <= 1'b1;
            mem_addr <= a;
        end
    endtask

    task wr;
        input [AW-1:0] a;
        input [DW-1:0] data;
        begin
            mem_en    <= 1'b1;
            mem_we    <= 1'b1;
            mem_addr  <= a;
            mem_wdata <= data;
        end
    endtask

    always @(posedge clk) begin
        if (rst) begin
            state  <= S_IDLE;
            busy   <= 1'b0;
            done   <= 1'b0;
            mem_en <= 1'b0;
            mem_we <= 1'b0;
            cycles <= 32'd0;
        end else begin
            done   <= 1'b0;
            mem_en <= 1'b0;
            mem_we <= 1'b0;
            if (busy)
                cycles <= cycles + 32'd1;

            case (state)
                S_IDLE: begin
                    if (start) begin
                        busy   <= 1'b1;
                        cycles <= 32'd0;
                        idx    <= {AW{1'b0}};
                        size   <= {AW{1'b0}};
                        state  <= (n_nodes == {AW{1'b0}}) ? S_MAIN : S_INIT;
                    end
                end
                S_INIT: begin
                    wr(out_base + idx, {DW{1'b1}});
                    idx <= idx + one;
                    if (idx == n_nodes - one)
                        state <= S_SEED;
                end
                S_SEED: begin
                    wr(out_base + src, {DW{1'b0}});
                    pd       <= {DW{1'b0}};
                    pv       <= src;
                    ret_edge <= 1'b0;
                    state    <= S_PU0;
                end
                // ---- push ------------------------------------------------------------
                S_PU0: begin
                    i     <= size;
                    size  <= size + one;
                    state <= S_PU1;
                end
                S_PU1: begin
                    if (i == {AW{1'b0}}) begin
                        state <= S_PUW0;
                    end else begin
                        rd(haddr(parent, 1'b0));
                        state <= S_PU2;
                    end
                end
                S_PU2: state <= S_PU3;
                S_PU3: begin
                    if (mem_rdata <= pd) begin
                        state <= S_PUW0;
                    end else begin
                        kp <= mem_rdata;
                        rd(haddr(parent, 1'b1));
                        state <= S_PU4;
                    end
                end
                S_PU4: begin
                    wr(haddr(i, 1'b0), kp);
                    state <= S_PU5;
                end
                S_PU5: begin
                    wr(haddr(i, 1'b1), mem_rdata);
                    i     <= parent;
                    state <= S_PU1;
                end
                S_PUW0: begin
                    wr(haddr(i, 1'b0), pd);
                    state <= S_PUW1;
                end
                S_PUW1: begin
                    wr(haddr(i, 1'b1), {{(DW-AW){1'b0}}, pv});
                    state <= ret_edge ? S_EDGE : S_MAIN;
                end
                // ---- pop --------------------------------------------------------------
                S_MAIN: begin
                    if (size == {AW{1'b0}}) begin
                        busy  <= 1'b0;
                        done  <= 1'b1;
                        state <= S_IDLE;
                    end else begin
                        rd(haddr({AW{1'b0}}, 1'b0));
                        state <= S_PO1;
                    end
                end
                S_PO1: begin
                    rd(haddr({AW{1'b0}}, 1'b1));
                    size  <= size - one;
                    state <= S_PO2;
                end
                S_PO2: begin
                    d <= mem_rdata;
                    if (size != {AW{1'b0}})
                        rd(haddr(size, 1'b0));
                    state <= S_PO3;
                end
                S_PO3: begin
                    u <= mem_rdata[AW-1:0];
                    i <= {AW{1'b0}};
                    if (size != {AW{1'b0}}) begin
                        rd(haddr(size, 1'b1));
                        state <= S_PO4;
                    end else begin
                        state <= S_DU0;
                    end
                end
                S_PO4: begin
                    kl    <= mem_rdata;
                    state <= S_PO5;
                end
                S_PO5: begin
                    nl    <= mem_rdata[AW-1:0];
                    state <= S_SD0;
                end
                // ---- sift down ------------------------------------------------------------
                S_SD0: begin
                    c <= left;
                    if (left >= size) begin
                        state <= S_SDW0;
                    end else begin
                        rd(haddr(left, 1'b0));
                        state <= S_SD1;
                    end
                end
                S_SD1: begin
                    has_r <= (c + one < size);
                    if (c + one < size)
                        rd(haddr(c + one, 1'b0));
                    state <= S_SD2;
                end
                S_SD2: begin
                    kc    <= mem_rdata;
                    state <= S_SD3;
                end
                S_SD3: begin
                    if (has_r && mem_rdata < kc) begin
                        kc <= mem_rdata;
                        c  <= c + one;
                    end
                    state <= S_SD4;
                end
                S_SD4: begin
                    if (kc >= kl) begin
                        state <= S_SDW0;
                    end else begin
                        rd(haddr(c, 1'b1));
                        state <= S_SD5;
                    end
                end
                S_SD5: begin
                    wr(haddr(i, 1'b0), kc);
                    state <= S_SD6;
                end
                S_SD6: begin
                    wr(haddr(i, 1'b1), mem_rdata);
                    i     <= c;
                    state <= S_SD0;
                end
                S_SDW0: begin
                    wr(haddr(i, 1'b0), kl);
                    state <= S_SDW1;
                end
                S_SDW1: begin
                    wr(haddr(i, 1'b1), {{(DW-AW){1'b0}}, nl});
                    state <= S_DU0;
                end
                // ---- relax ------------------------------------------------------------------
                S_DU0: begin
                    rd(out_base + u);
                    state <= S_DU1;
                end
                S_DU1: state <= S_DU2;
                S_DU2: begin
                    if (d > mem_rdata) begin
                        state <= S_MAIN;                 // a stale entry
                    end else begin
                        rd(row_base + u);
                        state <= S_DU3;
                    end
                end
                S_DU3: begin
                    rd(row_base + u + one);
                    state <= S_DU4;
                end
                S_DU4: begin
                    e     <= mem_rdata[AW-1:0];
                    state <= S_DU5;
                end
                S_DU5: begin
                    e_end <= mem_rdata[AW-1:0];
                    state <= S_EDGE;
                end
                S_EDGE: begin
                    if (e == e_end) begin
                        state <= S_MAIN;
                    end else begin
                        rd(col_base + e);
                        state <= S_ED1;
                    end
                end
                S_ED1: begin
                    rd(wgt_base + e);
                    e     <= e + one;
                    state <= S_ED2;
                end
                S_ED2: begin
                    v <= mem_rdata[AW-1:0];
                    rd(out_base + mem_rdata[AW-1:0]);
                    state <= S_ED3;
                end
                S_ED3: begin
                    nd    <= sum[DW] ? {DW{1'b1}} : sum[DW-1:0];
                    state <= S_ED4;
                end
                S_ED4: begin
                    if (nd < mem_rdata) begin
                        wr(out_base + v, nd);
                        pd       <= nd;
                        pv       <= v;
                        ret_edge <= 1'b1;
                        state    <= S_PU0;
                    end else begin
                        state <= S_EDGE;
                    end
                end
                default: state <= S_IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
