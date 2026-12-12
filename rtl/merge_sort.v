// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// merge_sort
//   Bottom-up merge sort of n_keys unsigned keys in an external memory with a
//   read port and a write port (a simple dual-port RAM of 2^AW words).
//
//   The keys start in the lower half of the memory, at addresses 0 .. n-1. Each
//   pass merges pairs of sorted runs from one half into the other and doubles
//   the run length. `sorted_upper` says in which half the sorted keys end:
//   0 = lower half, 1 = upper half (address 2^(AW-1) + index). The sort is
//   stable: of two equal keys the one from the left run goes first.
//
//   One key per clock. Merging needs the heads of both runs, and the RAM
//   answers a read one clock later. The kernel therefore keeps two keys of each
//   run in registers (head and next) and reads one key ahead for the run it
//   has just taken a key from. With both buffers full it writes one key per
//   clock and reads one key per clock. Each pair of runs costs 6 to 8 clocks on
//   top of its keys: one for its bounds, three until both heads are valid, up to
//   two while the buffers fill, and two to end the pair. A sort of N keys takes
//   about N * ceil(log2 N) + 6.4 * N clocks, so the early passes with short runs
//   are the expensive ones.
//
//   Pulse `start` with n_keys stable; it must stay stable while `busy` is high.
//   `done` pulses for one clock at the end and `cycles` holds the clock count.
//
//   Memory ports
//     read   rd_en and rd_addr are combinational; rd_data is valid in the
//            clock after rd_en (read latency 1).
//     write  wr_en, wr_addr, wr_data are registered.
//   A read and a write never use the same address in one clock, because they
//   are always in different halves.
//
//   Timing: the longest path compares the two head registers, picks the run
//   and drives rd_addr into the RAM.
//
//   Parameters
//     AW  address width of the memory, 2 or more. n_keys is 0 to 2^(AW-1).
//     DW  key width.
//
//   Author : Omar Elsayed, 2026.
// -----------------------------------------------------------------------------
`default_nettype none

module merge_sort #(
    parameter integer AW = 12,
    parameter integer DW = 32
) (
    input  wire            clk,
    input  wire            rst,
    input  wire            start,
    input  wire [AW-1:0]   n_keys,
    output reg             busy,
    output reg             done,
    output reg             sorted_upper,
    output reg  [31:0]     cycles,
    // read port
    output wire            rd_en,
    output wire [AW-1:0]   rd_addr,
    input  wire [DW-1:0]   rd_data,
    // write port
    output reg             wr_en,
    output reg  [AW-1:0]   wr_addr,
    output reg  [DW-1:0]   wr_data
);
    localparam [2:0] S_IDLE  = 3'd0,
                     S_PASS  = 3'd1,    // another pass needed?
                     S_SET   = 3'd2,    // bounds of the next pair of runs
                     S_RUN   = 3'd3,    // merge one pair
                     S_NEXT  = 3'd4,    // next pair, or next pass
                     S_DONE  = 3'd5;

    reg [2:0]    state;
    reg          sel;               // half that holds the runs of this pass
    reg [AW-1:0] width;             // run length of this pass
    reg [AW-1:0] pair;              // index of the first key of the pair
    reg [AW-1:0] mid, top;          // pair + width, pair + 2 * width
    reg [AW-1:0] pa, ea, pb, eb;    // next key to read and end, for both runs
    reg [AW-1:0] k;                 // next index to write

    // two keys of each run: head and next
    reg [DW-1:0] ha, na, hb, nb;
    reg          ha_v, na_v, hb_v, nb_v;
    reg          pend_v, pend_b;    // a read was issued last clock (for run B)

    wire [AW-1:0] one = {{(AW-1){1'b0}}, 1'b1};

    wire in_a = pend_v && !pend_b;              // rd_data is a key of run A
    wire in_b = pend_v && pend_b;
    wire more_a = (pa != ea);                   // keys of the run not yet read
    wire more_b = (pb != eb);
    wire dr_a = !ha_v && !na_v && !in_a && !more_a;      // run A is used up
    wire dr_b = !hb_v && !nb_v && !in_b && !more_b;

    wire run    = (state == S_RUN);
    wire take   = run && (ha_v || dr_a) && (hb_v || dr_b) && !(dr_a && dr_b);
    wire from_b = !ha_v || (hb_v && hb < ha);   // A wins a tie: stable
    wire take_a = take && !from_b;
    wire take_b = take && from_b;

    // keys held or on their way, per run
    wire [1:0] cnt_a = {1'b0, ha_v} + {1'b0, na_v} + {1'b0, in_a};
    wire [1:0] cnt_b = {1'b0, hb_v} + {1'b0, nb_v} + {1'b0, in_b};
    wire want_a = more_a && !cnt_a[1];
    wire want_b = more_b && !cnt_b[1];

    // Read for the run a key was just taken from; otherwise fill the emptier one.
    wire rd_a = run && ((take_a && more_a) ? 1'b1 :
                        (take_b && more_b) ? 1'b0 :
                        (want_a && !take_a && (!want_b || take_b || cnt_a <= cnt_b)));
    wire rd_b = run && !rd_a && ((take_b && more_b) || (want_b && !take_b));

    assign rd_en   = rd_a || rd_b;
    assign rd_addr = {sel, rd_a ? pa[AW-2:0] : pb[AW-2:0]};

    always @(posedge clk) begin
        if (rst) begin
            state  <= S_IDLE;
            busy   <= 1'b0;
            done   <= 1'b0;
            wr_en  <= 1'b0;
            pend_v <= 1'b0;
            cycles <= 32'd0;
            sorted_upper <= 1'b0;
        end else begin
            done   <= 1'b0;
            wr_en  <= 1'b0;
            pend_v <= rd_en;
            pend_b <= rd_b;
            if (busy)
                cycles <= cycles + 32'd1;

            case (state)
                S_IDLE: begin
                    if (start) begin
                        busy   <= 1'b1;
                        cycles <= 32'd0;
                        sel    <= 1'b0;
                        width  <= one;
                        pair   <= {AW{1'b0}};
                        state  <= S_PASS;
                    end
                end
                S_PASS: begin
                    if (width >= n_keys) begin
                        state <= S_DONE;
                    end else begin
                        mid   <= width;
                        top   <= {width[AW-2:0], 1'b0};
                        state <= S_SET;
                    end
                end
                S_SET: begin
                    pa    <= pair;
                    ea    <= (mid < n_keys) ? mid : n_keys;
                    pb    <= (mid < n_keys) ? mid : n_keys;
                    eb    <= (top < n_keys) ? top : n_keys;
                    k     <= pair;
                    ha_v  <= 1'b0;
                    na_v  <= 1'b0;
                    hb_v  <= 1'b0;
                    nb_v  <= 1'b0;
                    state <= S_RUN;
                end
                S_RUN: begin
                    if (take) begin
                        wr_en   <= 1'b1;
                        wr_addr <= {~sel, k[AW-2:0]};
                        wr_data <= from_b ? hb : ha;
                        k       <= k + one;
                    end
                    if (rd_a) pa <= pa + one;
                    if (rd_b) pb <= pb + one;

                    // run A: head and next
                    if (take_a) begin
                        if (na_v) begin
                            ha   <= na;
                            na   <= rd_data;
                            na_v <= in_a;
                        end else begin
                            ha   <= rd_data;
                            ha_v <= in_a;
                        end
                    end else if (in_a) begin
                        if (!ha_v) begin
                            ha   <= rd_data;
                            ha_v <= 1'b1;
                        end else begin
                            na   <= rd_data;
                            na_v <= 1'b1;
                        end
                    end
                    // run B
                    if (take_b) begin
                        if (nb_v) begin
                            hb   <= nb;
                            nb   <= rd_data;
                            nb_v <= in_b;
                        end else begin
                            hb   <= rd_data;
                            hb_v <= in_b;
                        end
                    end else if (in_b) begin
                        if (!hb_v) begin
                            hb   <= rd_data;
                            hb_v <= 1'b1;
                        end else begin
                            nb   <= rd_data;
                            nb_v <= 1'b1;
                        end
                    end

                    if (dr_a && dr_b)
                        state <= S_NEXT;
                end
                S_NEXT: begin
                    if (top >= n_keys) begin            // the pass is complete
                        sel   <= ~sel;
                        width <= {width[AW-2:0], 1'b0};
                        pair  <= {AW{1'b0}};
                        state <= S_PASS;
                    end else begin
                        pair  <= top;
                        mid   <= top + width;
                        top   <= top + {width[AW-2:0], 1'b0};
                        state <= S_SET;
                    end
                end
                S_DONE: begin
                    busy         <= 1'b0;
                    done         <= 1'b1;
                    sorted_upper <= sel;
                    state        <= S_IDLE;
                end
                default: state <= S_IDLE;
            endcase
        end
    end

    /* verilator lint_off UNUSEDSIGNAL */
    wire unused = &{1'b0, pa[AW-1], pb[AW-1], k[AW-1], width[AW-1]};
    /* verilator lint_on UNUSEDSIGNAL */
endmodule

`default_nettype wire
