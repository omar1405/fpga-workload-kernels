// -----------------------------------------------------------------------------
// mem_trace_recorder: record the accesses on a synchronous memory port.
//
// The recorder only listens. It never slows the port it watches: when its
// record FIFO is full, records are dropped, counted, and a sticky flag is set.
//
// Tapped port: an access happens on every clock with mem_en high. mem_we
// selects a write. Read data arrives on mem_rdata RD_LATENCY clocks after the
// access (1 for a plain block RAM, 2 with its output register).
//
// Records (one word on m_tdata, REC_W = 2 + DELTA_W + AW + DW bits):
//
//     { gap, we, delta[DELTA_W-1:0], addr[AW-1:0], data[DW-1:0] }
//
//   gap = 0  an access. `delta` is the number of idle clocks between the
//            previous access and this one (0 = back to back). `data` is the
//            write data of a write or the read data of a read.
//   gap = 1  no access: `delta` idle clocks have passed. The recorder emits a
//            gap record every time the idle count reaches 2**DELTA_W - 1, so
//            the delta of an access record is always smaller than that.
//
// A trace starts at the first access after reset or after `enable` rises: that
// access has delta 0, and the idle clocks before it are not recorded.
//
// Parameters
//   AW, DW        address and data width of the tapped port
//   DELTA_W       width of the idle counter, 2 or more
//   RD_LATENCY    1 or 2
//   FIFO_DEPTH    records the FIFO holds, a power of two, 2 or more
//   FIFO_OUT_REG  1 adds the RAM output register to the FIFO (for deep FIFOs)
//   CNT_W         width of the `dropped` counter (it saturates)
// -----------------------------------------------------------------------------
`default_nettype none

module mem_trace_recorder #(
    parameter AW           = 16,
    parameter DW           = 32,
    parameter DELTA_W      = 8,
    parameter RD_LATENCY   = 1,
    parameter FIFO_DEPTH   = 16,
    parameter FIFO_OUT_REG = 0,
    parameter CNT_W        = 32
) (
    input  wire                       clk,
    input  wire                       rst,
    input  wire                       enable,      // record while high

    // tapped memory port (inputs only)
    input  wire                       mem_en,
    input  wire                       mem_we,
    input  wire [AW-1:0]              mem_addr,
    input  wire [DW-1:0]              mem_wdata,
    input  wire [DW-1:0]              mem_rdata,

    // records
    output wire [2+DELTA_W+AW+DW-1:0] m_tdata,
    output wire                       m_tvalid,
    input  wire                       m_tready,

    output wire                       overflow,    // sticky: at least one record was dropped
    output wire [CNT_W-1:0]           dropped      // number of dropped records
);

    localparam REC_W = 2 + DELTA_W + AW + DW;

    localparam [DELTA_W-1:0] D_ZERO = {DELTA_W{1'b0}};
    localparam [DELTA_W-1:0] D_ONE  = {{(DELTA_W-1){1'b0}}, 1'b1};
    localparam [DELTA_W-1:0] D_MAX  = {DELTA_W{1'b1}};

    // ---- stage 0: the access and its idle count -------------------------------
    reg [DELTA_W-1:0] idle_r;        // idle clocks since the last access or gap record
    reg               armed_r;       // the first access has been seen
    reg               s_valid [0:RD_LATENCY-1];
    reg               s_gap   [0:RD_LATENCY-1];
    reg               s_we    [0:RD_LATENCY-1];
    reg [DELTA_W-1:0] s_delta [0:RD_LATENCY-1];
    reg [AW-1:0]      s_addr  [0:RD_LATENCY-1];
    reg [DW-1:0]      s_wdata [0:RD_LATENCY-1];

    wire access   = enable && mem_en;
    wire gap_full = (idle_r == D_MAX - D_ONE);    // this idle clock completes a gap

    always @(posedge clk) begin
        if (rst) begin
            idle_r     <= D_ZERO;
            armed_r    <= 1'b0;
            s_valid[0] <= 1'b0;
        end else if (!enable) begin
            idle_r     <= D_ZERO;
            armed_r    <= 1'b0;
            s_valid[0] <= 1'b0;
        end else if (access) begin
            idle_r     <= D_ZERO;
            armed_r    <= 1'b1;
            s_valid[0] <= 1'b1;
        end else if (armed_r) begin
            idle_r     <= gap_full ? D_ZERO : idle_r + D_ONE;
            s_valid[0] <= gap_full;
        end else begin
            s_valid[0] <= 1'b0;
        end
    end

    always @(posedge clk) begin
        s_gap[0]   <= !access;
        s_we[0]    <= mem_we;
        s_delta[0] <= access ? idle_r : D_MAX;
        s_addr[0]  <= mem_addr;
        s_wdata[0] <= mem_wdata;
    end

    // ---- wait for the read data --------------------------------------------------
    genvar g;
    generate
        for (g = 1; g < RD_LATENCY; g = g + 1) begin : g_wait
            always @(posedge clk) begin
                if (rst) s_valid[g] <= 1'b0;
                else     s_valid[g] <= s_valid[g-1];
            end

            always @(posedge clk) begin
                s_gap[g]   <= s_gap[g-1];
                s_we[g]    <= s_we[g-1];
                s_delta[g] <= s_delta[g-1];
                s_addr[g]  <= s_addr[g-1];
                s_wdata[g] <= s_wdata[g-1];
            end
        end
    endgenerate

    // ---- the record -----------------------------------------------------------------
    localparam L = RD_LATENCY - 1;

    reg             rec_valid_r;
    reg [REC_W-1:0] rec_r;

    wire         rec_is_read = !s_gap[L] && !s_we[L];
    wire [AW-1:0] rec_addr   = s_gap[L] ? {AW{1'b0}} : s_addr[L];
    wire [DW-1:0] rec_data   = s_gap[L] ? {DW{1'b0}} : (rec_is_read ? mem_rdata : s_wdata[L]);

    always @(posedge clk) begin
        if (rst) rec_valid_r <= 1'b0;
        else     rec_valid_r <= s_valid[L];
    end

    always @(posedge clk)
        rec_r <= {s_gap[L], s_we[L] && !s_gap[L], s_delta[L], rec_addr, rec_data};

    // ---- FIFO, never back-pressured from this side ---------------------------------
    wire fifo_ready;
    /* verilator lint_off UNUSEDSIGNAL */
    wire                        fifo_last;
    wire [$clog2(FIFO_DEPTH):0] fifo_count;
    wire                        fifo_af, fifo_ae, fifo_pd;
    /* verilator lint_on UNUSEDSIGNAL */

    axis_fifo #(
        .DATA_W  (REC_W),
        .DEPTH   (FIFO_DEPTH),
        .OUT_REG (FIFO_OUT_REG)
    ) u_fifo (
        .clk          (clk),
        .rst          (rst),
        .s_tdata      (rec_r),
        .s_tlast      (1'b0),
        .s_tvalid     (rec_valid_r),
        .s_tready     (fifo_ready),
        .s_drop       (1'b0),
        .m_tdata      (m_tdata),
        .m_tlast      (fifo_last),
        .m_tvalid     (m_tvalid),
        .m_tready     (m_tready),
        .count        (fifo_count),
        .almost_full  (fifo_af),
        .almost_empty (fifo_ae),
        .pkt_dropped  (fifo_pd)
    );

    reg             overflow_r;
    reg [CNT_W-1:0] dropped_r;

    wire drop = rec_valid_r && !fifo_ready;

    always @(posedge clk) begin
        if (rst) begin
            overflow_r <= 1'b0;
            dropped_r  <= {CNT_W{1'b0}};
        end else if (drop) begin
            overflow_r <= 1'b1;
            if (dropped_r != {CNT_W{1'b1}})
                dropped_r <= dropped_r + {{(CNT_W-1){1'b0}}, 1'b1};
        end
    end

    assign overflow = overflow_r;
    assign dropped  = dropped_r;

endmodule

`default_nettype wire
