// -----------------------------------------------------------------------------
// ram_sdp: simple dual-port RAM (one write port, one read port), inferred.
//
// The write port and the read port have their own clocks. Tie both to the same
// net for a single-clock memory. The read is synchronous (one register after the
// array, loaded when `re` is high), which is the form block RAM needs. A second,
// optional register (OUT_REG = 1, loaded when `regce` is high) maps to the
// block RAM output register and shortens the clock-to-out path.
//
// Parameters
//   DATA_W     word width in bits, a multiple of BYTE_W
//   ADDR_W     address width; the memory has 2**ADDR_W words
//   BYTE_W     bits per write-enable lane (8 or 9 for block RAM byte enables;
//              set BYTE_W = DATA_W for a single write enable)
//   OUT_REG    0: read latency 1 clock.  1: read latency 2 clocks
//   RDW_MODE   what `rdata` shows when the same address is written and read on
//              the same clock edge (only meaningful when both clocks are the
//              same net):
//                0  old data (read-first). The plain template.
//                1  new data for the written lanes, old data for the others.
//                   Built with a bypass: address comparator, DATA_W registers
//                   and a 2:1 multiplexer on the read data.
//                2  don't care. Same hardware as 0. In simulation the read
//                   word is X, so a design that depends on it fails visibly.
//                   Use this when the clocks differ or collisions cannot occur.
//   RAM_STYLE  value of the ram_style attribute on the array: "auto", "block"
//              or "distributed" (Vivado and Yosys read it)
//   INIT_FILE  optional $readmemh file with the initial contents ("" = none)
// -----------------------------------------------------------------------------
`default_nettype none

module ram_sdp #(
    parameter DATA_W    = 32,
    parameter ADDR_W    = 10,
    parameter BYTE_W    = 8,
    parameter OUT_REG   = 0,
    parameter RDW_MODE  = 0,
    /* verilator lint_off UNUSEDPARAM */  // used only in the ram_style attribute
    parameter RAM_STYLE = "auto",
    /* verilator lint_on UNUSEDPARAM */
    parameter INIT_FILE = ""
) (
    input  wire                     wr_clk,
    input  wire [DATA_W/BYTE_W-1:0] we,
    input  wire [ADDR_W-1:0]        waddr,
    input  wire [DATA_W-1:0]        wdata,

    input  wire                     rd_clk,
    input  wire                     re,
    input  wire                     regce,
    input  wire [ADDR_W-1:0]        raddr,
    output wire [DATA_W-1:0]        rdata
);

    localparam NB = DATA_W / BYTE_W;

    (* ram_style = RAM_STYLE *)
    reg [DATA_W-1:0] mem [0:(1 << ADDR_W) - 1];

    generate
        if (INIT_FILE != "") begin : g_init
            initial $readmemh(INIT_FILE, mem);
        end
    endgenerate

    // Write port: one always block per write-enable lane.
    genvar b;
    generate
        for (b = 0; b < NB; b = b + 1) begin : g_wr
            always @(posedge wr_clk) begin
                if (we[b])
                    mem[waddr][b*BYTE_W +: BYTE_W] <= wdata[b*BYTE_W +: BYTE_W];
            end
        end
    endgenerate

    // Read port: the register that block RAM has after the array.
    reg [DATA_W-1:0] q;

    always @(posedge rd_clk) begin
        if (re) begin
            q <= mem[raddr];
`ifndef SYNTHESIS
            if (RDW_MODE == 2 && (|we) && waddr == raddr)
                q <= {DATA_W{1'bx}};
`endif
        end
    end

    // RDW_MODE 1: forward the written lanes around the array.
    wire [DATA_W-1:0] q_rdw;

    generate
        if (RDW_MODE == 1) begin : g_bypass
            reg [NB-1:0]     byp_en;
            reg [DATA_W-1:0] byp_data;

            always @(posedge rd_clk) begin
                if (re) begin
                    byp_en   <= (waddr == raddr) ? we : {NB{1'b0}};
                    byp_data <= wdata;
                end
            end

            for (b = 0; b < NB; b = b + 1) begin : g_mux
                assign q_rdw[b*BYTE_W +: BYTE_W] = byp_en[b] ? byp_data[b*BYTE_W +: BYTE_W]
                                                             : q[b*BYTE_W +: BYTE_W];
            end
        end else begin : g_no_bypass
            assign q_rdw = q;
        end
    endgenerate

    // Optional output register.
    generate
        if (OUT_REG != 0) begin : g_outreg
            reg [DATA_W-1:0] q2;

            always @(posedge rd_clk) begin
                if (regce)
                    q2 <= q_rdw;
            end

            assign rdata = q2;
        end else begin : g_no_outreg
            wire unused_regce = regce;
            assign rdata = q_rdw;
        end
    endgenerate

endmodule

`default_nettype wire
