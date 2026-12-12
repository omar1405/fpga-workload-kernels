// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// bfs
//   Breadth-first search on a graph in compressed sparse row (CSR) form. All
//   data is in one external memory behind a plain synchronous port:
//
//     row[0 .. V]      row[u] .. row[u+1]-1 are the edges that leave node u
//     col[0 .. E-1]    destination node of each edge
//     out[0 .. V-1]    written: level of each node, all ones if not reached
//     queue[0 .. V-1]  written: the nodes in the order they were reached
//     vis[0 .. V/32]   written: one visited bit per node, 32 nodes per word
//
//   The base address of each region is an input, so the memory map is the
//   caller's choice. Pulse `start` with the inputs stable; they must stay
//   stable while `busy` is high. `done` pulses for one clock at the end, and
//   `cycles` holds the number of clocks the run took.
//
//   Memory port: en, we, addr, wdata are registered outputs; rdata is valid in
//   the clock after the one in which en is high (read latency 1). The kernel
//   makes at most one access per clock.
//
//   Cost: 2 writes per node to initialize, then 7 clocks per node taken from
//   the queue, 5 clocks per edge to a visited node and 8 per edge to a new one.
//
//   Parameters
//     AW  address width, 6 or more. Node numbers and edge offsets must fit in
//         AW bits.
//     DW  word width, 32 or more is usual; at least AW, and a multiple of 32
//         is not required. The visited bitmap always holds 32 nodes per word,
//         so DW must be 32 or more.
//
//   Author : Omar Elsayed, 2026.
// -----------------------------------------------------------------------------
`default_nettype none

module bfs #(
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
    input  wire [AW-1:0]   out_base,
    input  wire [AW-1:0]   queue_base,
    input  wire [AW-1:0]   vis_base,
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
    localparam [4:0] S_IDLE  = 5'd0,
                     S_INITL = 5'd1,    // out[i] = all ones
                     S_INITV = 5'd2,    // vis[j] = 0
                     S_SEED0 = 5'd3,    // out[src] = 0
                     S_SEED1 = 5'd4,    // vis bit of src
                     S_SEED2 = 5'd5,    // queue[0] = src
                     S_NODE  = 5'd6,    // read queue[head]
                     S_N1    = 5'd7,
                     S_N2    = 5'd8,    // u; read out[u]
                     S_N3    = 5'd9,    // read row[u]
                     S_N4    = 5'd10,   // read row[u+1]; level + 1
                     S_N5    = 5'd11,   // first edge
                     S_N6    = 5'd12,   // end of the edges
                     S_EDGE  = 5'd13,   // read col[e]
                     S_E1    = 5'd14,
                     S_E2    = 5'd15,   // v; read vis word
                     S_E3    = 5'd16,
                     S_E4    = 5'd17,   // visited? if not, set the bit
                     S_E5    = 5'd18,   // out[v] = level + 1
                     S_E6    = 5'd19;   // queue[tail] = v

    reg [4:0]    state;
    reg [AW-1:0] idx;        // loop counter of the two init sweeps
    reg [AW-1:0] head, tail; // queue pointers
    reg [AW-1:0] u, v;
    reg [AW-1:0] e, e_end;
    reg [DW-1:0] next_level;

    wire [AW-1:0] vis_words = (n_nodes + {{(AW-5){1'b0}}, 5'd31}) >> 5;
    wire [AW-1:0] u_now     = mem_rdata[AW-1:0];
    wire [31:0]   vis_word  = mem_rdata[31:0];
    wire [DW-1:0] v_bit     = {{(DW-1){1'b0}}, 1'b1} << v[4:0];
    wire [DW-1:0] src_bit   = {{(DW-1){1'b0}}, 1'b1} << src[4:0];
    wire [AW-1:0] one       = {{(AW-1){1'b0}}, 1'b1};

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
                        state  <= (n_nodes == {AW{1'b0}}) ? S_NODE : S_INITL;
                        head   <= {AW{1'b0}};
                        tail   <= {AW{1'b0}};
                    end
                end
                S_INITL: begin
                    mem_en    <= 1'b1;
                    mem_we    <= 1'b1;
                    mem_addr  <= out_base + idx;
                    mem_wdata <= {DW{1'b1}};
                    if (idx == n_nodes - one) begin
                        idx   <= {AW{1'b0}};
                        state <= S_INITV;
                    end else begin
                        idx <= idx + one;
                    end
                end
                S_INITV: begin
                    mem_en    <= 1'b1;
                    mem_we    <= 1'b1;
                    mem_addr  <= vis_base + idx;
                    mem_wdata <= {DW{1'b0}};
                    idx       <= idx + one;
                    if (idx == vis_words - one)
                        state <= S_SEED0;
                end
                S_SEED0: begin
                    mem_en    <= 1'b1;
                    mem_we    <= 1'b1;
                    mem_addr  <= out_base + src;
                    mem_wdata <= {DW{1'b0}};
                    state     <= S_SEED1;
                end
                S_SEED1: begin
                    mem_en    <= 1'b1;
                    mem_we    <= 1'b1;
                    mem_addr  <= vis_base + (src >> 5);
                    mem_wdata <= src_bit;
                    state     <= S_SEED2;
                end
                S_SEED2: begin
                    mem_en    <= 1'b1;
                    mem_we    <= 1'b1;
                    mem_addr  <= queue_base;
                    mem_wdata <= {{(DW-AW){1'b0}}, src};
                    tail      <= one;
                    state     <= S_NODE;
                end
                // ---- take a node from the queue ---------------------------------
                S_NODE: begin
                    if (head == tail) begin
                        busy  <= 1'b0;
                        done  <= 1'b1;
                        state <= S_IDLE;
                    end else begin
                        mem_en   <= 1'b1;
                        mem_addr <= queue_base + head;
                        head     <= head + one;
                        state    <= S_N1;
                    end
                end
                S_N1: state <= S_N2;
                S_N2: begin
                    u        <= u_now;
                    mem_en   <= 1'b1;
                    mem_addr <= out_base + u_now;
                    state    <= S_N3;
                end
                S_N3: begin
                    mem_en   <= 1'b1;
                    mem_addr <= row_base + u;
                    state    <= S_N4;
                end
                S_N4: begin
                    mem_en     <= 1'b1;
                    mem_addr   <= row_base + u + one;
                    next_level <= mem_rdata + {{(DW-1){1'b0}}, 1'b1};
                    state      <= S_N5;
                end
                S_N5: begin
                    e     <= mem_rdata[AW-1:0];
                    state <= S_N6;
                end
                S_N6: begin
                    e_end <= mem_rdata[AW-1:0];
                    state <= S_EDGE;
                end
                // ---- one edge ---------------------------------------------------------
                S_EDGE: begin
                    if (e == e_end) begin
                        state <= S_NODE;
                    end else begin
                        mem_en   <= 1'b1;
                        mem_addr <= col_base + e;
                        e        <= e + one;
                        state    <= S_E1;
                    end
                end
                S_E1: state <= S_E2;
                S_E2: begin
                    v        <= mem_rdata[AW-1:0];
                    mem_en   <= 1'b1;
                    mem_addr <= vis_base + (mem_rdata[AW-1:0] >> 5);
                    state    <= S_E3;
                end
                S_E3: state <= S_E4;
                S_E4: begin
                    if (vis_word[v[4:0]]) begin
                        state <= S_EDGE;
                    end else begin
                        mem_en    <= 1'b1;
                        mem_we    <= 1'b1;
                        mem_addr  <= vis_base + (v >> 5);
                        mem_wdata <= mem_rdata | v_bit;
                        state     <= S_E5;
                    end
                end
                S_E5: begin
                    mem_en    <= 1'b1;
                    mem_we    <= 1'b1;
                    mem_addr  <= out_base + v;
                    mem_wdata <= next_level;
                    state     <= S_E6;
                end
                S_E6: begin
                    mem_en    <= 1'b1;
                    mem_we    <= 1'b1;
                    mem_addr  <= queue_base + tail;
                    mem_wdata <= {{(DW-AW){1'b0}}, v};
                    tail      <= tail + one;
                    state     <= S_EDGE;
                end
                default: state <= S_IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
