// -----------------------------------------------------------------------------
// sync_fifo_ctrl: pointers, flags and occupancy counter of a single-clock FIFO.
//
// The controller does not hold data. It drives the write and read addresses of
// a memory with synchronous read (ram_sdp) and works together with
// fifo_fwft_ctrl, which turns the registered memory output into a
// first-word-fall-through stream.
//
// The occupancy counter counts every item that has been accepted and has not
// left the FIFO yet, including the items in the output registers. The FIFO is
// full at exactly 2**ADDR_W items.
//
// Parameters
//   ADDR_W                address width; the FIFO holds 2**ADDR_W items
//   PACKET_MODE           0: every item is visible to the read side as soon as
//                            it is written.
//                         1: store and forward. A packet becomes visible when
//                            its last beat (wr_last) is written. A packet whose
//                            last beat arrives with wr_drop = 1 is discarded.
//                            A packet longer than 2**ADDR_W beats cannot be
//                            stored and is discarded too.
//   ALMOST_FULL_THRESH    almost_full  = (count >= ALMOST_FULL_THRESH)
//   ALMOST_EMPTY_THRESH   almost_empty = (count <= ALMOST_EMPTY_THRESH)
//
// All outputs are registers except ram_we, which is the write handshake.
// -----------------------------------------------------------------------------
`default_nettype none

module sync_fifo_ctrl #(
    parameter ADDR_W              = 4,
    parameter PACKET_MODE         = 0,
    parameter ALMOST_FULL_THRESH  = (1 << ADDR_W) - 1,
    parameter ALMOST_EMPTY_THRESH = 1
) (
    input  wire              clk,
    input  wire              rst,

    // write side
    input  wire              wr_valid,
    input  wire              wr_last,
    input  wire              wr_drop,
    output wire              wr_ready,
    output wire              ram_we,
    output wire [ADDR_W-1:0] ram_waddr,

    // read side
    input  wire              ram_re,      // memory read issued (only when !ram_empty)
    output wire [ADDR_W-1:0] ram_raddr,
    output wire              ram_empty,   // no visible item left in the memory
    input  wire              out_xfer,    // an item left the FIFO

    // status
    output wire [ADDR_W:0]   count,
    output wire              almost_full,
    output wire              almost_empty,
    output wire              pkt_dropped  // one-clock pulse per discarded packet
);

    localparam              PKT   = (PACKET_MODE != 0) ? 1'b1 : 1'b0;
    localparam [ADDR_W:0]   DEPTH = {1'b1, {ADDR_W{1'b0}}};
    localparam [ADDR_W:0]   ONE   = {{ADDR_W{1'b0}}, 1'b1};
    localparam [ADDR_W-1:0] ONE_A = ONE[ADDR_W-1:0];

    // Thresholds, widened by one bit so that T + 1 never wraps.
    localparam integer      AF_I   = ALMOST_FULL_THRESH;
    localparam integer      AE1_I  = ALMOST_EMPTY_THRESH + 1;   // almost_empty = !(count >= AE + 1)
    localparam [ADDR_W+1:0] AF_T   = AF_I[ADDR_W+1:0];
    localparam [ADDR_W+1:0] AE1_T  = AE1_I[ADDR_W+1:0];
    localparam [ADDR_W+1:0] ONE_X  = {{(ADDR_W+1){1'b0}}, 1'b1};

    reg [ADDR_W-1:0] wr_ptr_r;      // next write address
    reg [ADDR_W-1:0] commit_ptr_r;  // write address of the first beat of the open packet
    reg [ADDR_W-1:0] rd_ptr_r;      // next read address
    reg              ram_empty_r;
    reg [ADDR_W:0]   count_r;       // all items
    reg [ADDR_W:0]   ccount_r;      // items of complete packets (packet mode)
    reg              full_r;
    reg              ready_r;
    reg              drop_rest_r;   // discarding the rest of an oversize packet
    reg              oversize_r;    // FIFO full of one unfinished packet
    reg              af_r;
    reg              ae_r;
    reg              dropped_r;

    // ---- events of this clock ------------------------------------------------
    wire accept   = wr_valid && ready_r;
    wire is_last  = accept && wr_last;
    wire drop_now = PKT && is_last && wr_drop && !drop_rest_r;
    wire store    = accept && !drop_now && !drop_rest_r;
    wire commit   = PKT ? (store && wr_last) : store;
    wire rollback = drop_now || oversize_r;

    assign ram_we    = store;
    assign ram_waddr = wr_ptr_r;
    assign ram_raddr = rd_ptr_r;

    // ---- pointers --------------------------------------------------------------
    wire [ADDR_W-1:0] wr_ptr_inc = wr_ptr_r + ONE_A;
    wire [ADDR_W-1:0] rd_ptr_inc = rd_ptr_r + ONE_A;
    // The read side sees items up to the commit pointer. Without packet mode
    // that is the write pointer itself.
    wire [ADDR_W-1:0] visible_ptr = PKT ? commit_ptr_r : wr_ptr_r;

    always @(posedge clk) begin
        if (rst) begin
            wr_ptr_r     <= {ADDR_W{1'b0}};
            commit_ptr_r <= {ADDR_W{1'b0}};
            rd_ptr_r     <= {ADDR_W{1'b0}};
            ram_empty_r  <= 1'b1;
        end else begin
            if (rollback)
                wr_ptr_r <= commit_ptr_r;
            else if (store)
                wr_ptr_r <= wr_ptr_inc;

            if (commit)
                commit_ptr_r <= wr_ptr_inc;

            if (ram_re)
                rd_ptr_r <= rd_ptr_inc;

            // A commit always leaves at least one visible item in the memory.
            if (commit)
                ram_empty_r <= 1'b0;
            else if (ram_re)
                ram_empty_r <= (rd_ptr_inc == visible_ptr);
        end
    end

    // ---- occupancy ---------------------------------------------------------------
    wire [ADDR_W:0] store_x = {{ADDR_W{1'b0}}, store};
    wire [ADDR_W:0] out_x   = {{ADDR_W{1'b0}}, out_xfer};

    always @(posedge clk) begin
        if (rst) begin
            count_r     <= {(ADDR_W+1){1'b0}};
            ccount_r    <= {(ADDR_W+1){1'b0}};
            full_r      <= 1'b0;
            ready_r     <= 1'b0;
            drop_rest_r <= 1'b0;
            oversize_r  <= 1'b0;
            dropped_r   <= 1'b0;
        end else begin
            if (rollback)
                count_r <= ccount_r - out_x;
            else
                count_r <= count_r + store_x - out_x;

            if (commit)
                ccount_r <= count_r + ONE - out_x;
            else
                ccount_r <= ccount_r - out_x;

            // full = (count == DEPTH), by look-ahead on the registered count
            if (rollback) begin
                full_r  <= 1'b0;
                ready_r <= 1'b1;
            end else if (store && !out_xfer) begin
                full_r  <= (count_r == DEPTH - ONE);
                ready_r <= (count_r != DEPTH - ONE);
            end else if (out_xfer && !store) begin
                full_r  <= 1'b0;
                ready_r <= 1'b1;
            end else begin
                ready_r <= !full_r;
            end

            // Packet mode: the FIFO is full and holds no complete packet, so the
            // open packet can never be finished. Discard what is stored (one
            // clock later, through `rollback`) and then the rest of the packet.
            oversize_r <= PKT && full_r && (ccount_r == {(ADDR_W+1){1'b0}})
                              && !oversize_r && !drop_rest_r;
            if (oversize_r)
                drop_rest_r <= 1'b1;
            else if (is_last)
                drop_rest_r <= 1'b0;

            dropped_r <= rollback;
        end
    end

    // ---- almost full / almost empty ----------------------------------------------
    // The flags are registers that match count on every clock. To keep the
    // logic short they are not computed from the next count: the registered
    // counts are compared with T - 1, T and T + 1 and the result is picked by
    // the direction the count moves in.
    // A threshold of 0 or 2**ADDR_W + 1 makes some of these comparisons constant.
    /* verilator lint_off UNSIGNED */
    /* verilator lint_off CMPCONST */
    wire [ADDR_W+1:0] cnt_x  = {1'b0, count_r};
    wire [ADDR_W+1:0] ccnt_x = {1'b0, ccount_r};

    wire af_same  = (cnt_x  >= AF_T);
    wire af_up    = (AF_I == 0) || (cnt_x  >= AF_T - ONE_X);
    wire af_down  = (cnt_x  >= AF_T + ONE_X);
    wire af_roll  = out_xfer ? (ccnt_x >= AF_T + ONE_X) : (ccnt_x >= AF_T);

    wire ae_same  = (cnt_x  >= AE1_T);
    wire ae_up    = (AE1_I == 0) || (cnt_x  >= AE1_T - ONE_X);
    wire ae_down  = (cnt_x  >= AE1_T + ONE_X);
    wire ae_roll  = out_xfer ? (ccnt_x >= AE1_T + ONE_X) : (ccnt_x >= AE1_T);
    /* verilator lint_on CMPCONST */
    /* verilator lint_on UNSIGNED */

    always @(posedge clk) begin
        if (rst) begin
            af_r <= (AF_I == 0);
            ae_r <= (AE1_I != 0);
        end else if (rollback) begin
            af_r <= af_roll;
            ae_r <= !ae_roll;
        end else if (store && !out_xfer) begin
            af_r <= af_up;
            ae_r <= !ae_up;
        end else if (out_xfer && !store) begin
            af_r <= af_down;
            ae_r <= !ae_down;
        end else begin
            af_r <= af_same;
            ae_r <= !ae_same;
        end
    end

    assign wr_ready     = ready_r;
    assign ram_empty    = ram_empty_r;
    assign count        = count_r;
    assign almost_full  = af_r;
    assign almost_empty = ae_r;
    assign pkt_dropped  = dropped_r;

endmodule

`default_nettype wire
