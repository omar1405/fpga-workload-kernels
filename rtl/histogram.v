// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// histogram
//   Count the values of a stream into 2^BIN_W counters that live in an
//   external memory with a read port and a write port (a simple dual-port RAM).
//   One value per clock.
//
//   Pulse `start`. The kernel writes zero to every counter, then raises
//   s_tready and counts each value it accepts. The value with s_tlast is the
//   last one; after its count is written, `done` pulses for one clock and
//   `cycles` holds the clock count. Counters saturate at all ones.
//
//   Read-modify-write at one value per clock: a counter is read in the clock
//   its value arrives and written two clocks later. A value equal to one of the
//   two values ahead of it would read a count that is not in the RAM yet, so
//   the newer count is forwarded from the write register (one ahead) or from a
//   copy of it (two ahead). The address comparisons are made one clock early
//   and registered. The kernel never relies on what the RAM returns when the
//   same address is read and written in one clock.
//
//   Memory ports
//     read   rd_en and rd_addr are combinational; rd_data is valid in the
//            clock after rd_en (read latency 1).
//     write  wr_en, wr_addr, wr_data are registered.
//
//   Parameters
//     BIN_W  width of a value; the memory has 2^BIN_W counters.
//     CNT_W  width of a counter.
//
//   Author : Omar Elsayed, 2026.
// -----------------------------------------------------------------------------
`default_nettype none

module histogram #(
    parameter integer BIN_W = 8,
    parameter integer CNT_W = 32
) (
    input  wire               clk,
    input  wire               rst,
    input  wire               start,
    // values in
    input  wire [BIN_W-1:0]   s_tdata,
    input  wire               s_tvalid,
    output wire               s_tready,
    input  wire               s_tlast,
    output reg                busy,
    output reg                done,
    output reg  [31:0]        cycles,
    // read port
    output wire               rd_en,
    output wire [BIN_W-1:0]   rd_addr,
    input  wire [CNT_W-1:0]   rd_data,
    // write port
    output reg                wr_en,
    output reg  [BIN_W-1:0]   wr_addr,
    output reg  [CNT_W-1:0]   wr_data
);
    localparam [2:0] S_IDLE  = 3'd0,
                     S_CLEAR = 3'd1,    // counter[i] = 0
                     S_GAP   = 3'd2,    // the last clear is written
                     S_COUNT = 3'd3,
                     S_DRAIN = 3'd4,    // the last counts are written
                     S_DONE  = 3'd5;

    reg [2:0]       state;
    reg [BIN_W-1:0] sweep;
    reg             drain;

    // stage 1: the value whose counter is on rd_data
    reg             v1;
    reg [BIN_W-1:0] a1;
    reg             fwd1;           // same value one ahead: take wr_data
    reg             fwd2;           // same value two ahead: take wr_data_d
    reg [CNT_W-1:0] wr_data_d;      // the count written in the clock before

    wire fire = s_tvalid && s_tready;

    assign s_tready = (state == S_COUNT);
    assign rd_en    = fire;
    assign rd_addr  = s_tdata;

    wire [CNT_W-1:0] old_cnt = fwd1 ? wr_data : (fwd2 ? wr_data_d : rd_data);
    wire [CNT_W:0]   inc     = {1'b0, old_cnt} + {{CNT_W{1'b0}}, 1'b1};
    wire [CNT_W-1:0] new_cnt = inc[CNT_W] ? {CNT_W{1'b1}} : inc[CNT_W-1:0];

    always @(posedge clk) begin
        if (rst) begin
            state  <= S_IDLE;
            busy   <= 1'b0;
            done   <= 1'b0;
            wr_en  <= 1'b0;
            v1     <= 1'b0;
            fwd1   <= 1'b0;
            fwd2   <= 1'b0;
            cycles <= 32'd0;
        end else begin
            done  <= 1'b0;
            if (busy)
                cycles <= cycles + 32'd1;

            // stage 1 -> write
            wr_en     <= v1;
            wr_addr   <= a1;
            wr_data   <= new_cnt;
            wr_data_d <= wr_data;
            // stage 0 -> stage 1
            v1   <= fire;
            a1   <= s_tdata;
            fwd1 <= fire && v1 && (s_tdata == a1);
            fwd2 <= fire && wr_en && (s_tdata == wr_addr);

            case (state)
                S_IDLE: begin
                    if (start) begin
                        busy   <= 1'b1;
                        cycles <= 32'd0;
                        sweep  <= {BIN_W{1'b0}};
                        state  <= S_CLEAR;
                    end
                end
                S_CLEAR: begin
                    wr_en   <= 1'b1;
                    wr_addr <= sweep;
                    wr_data <= {CNT_W{1'b0}};
                    sweep   <= sweep + {{(BIN_W-1){1'b0}}, 1'b1};
                    if (&sweep)
                        state <= S_GAP;
                end
                S_GAP: state <= S_COUNT;
                S_COUNT: begin
                    if (fire && s_tlast) begin
                        drain <= 1'b0;
                        state <= S_DRAIN;
                    end
                end
                S_DRAIN: begin
                    drain <= 1'b1;
                    if (drain)
                        state <= S_DONE;
                end
                S_DONE: begin
                    busy  <= 1'b0;
                    done  <= 1'b1;
                    state <= S_IDLE;
                end
                default: state <= S_IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
