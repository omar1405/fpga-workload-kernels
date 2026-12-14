// -----------------------------------------------------------------------------
// sync_ram: single-port synchronous RAM, inferred. The memory that the tests
// replay traces on.
//
// An access happens on every clock with `en` high: a write when `we` is high,
// a read otherwise. A write also updates the read register with the old
// contents (read-first). Read data arrives RD_LATENCY clocks after the access.
//
// Parameters
//   AW, DW       address and data width; the RAM has 2**AW words
//   RD_LATENCY   1, or 2 for the extra output register
//   INIT_FILE    optional $readmemh file with the initial contents
// -----------------------------------------------------------------------------
`default_nettype none

module sync_ram #(
    parameter AW         = 10,
    parameter DW         = 32,
    parameter RD_LATENCY = 1,
    parameter INIT_FILE  = ""
) (
    input  wire          clk,
    input  wire          en,
    input  wire          we,
    input  wire [AW-1:0] addr,
    input  wire [DW-1:0] wdata,
    output wire [DW-1:0] rdata
);

    // Without the attribute Vivado chains up to eight block RAMs through their
    // cascade pins, and the read data passes all of them in one clock.
    (* cascade_height = 1 *) reg [DW-1:0] mem [0:(1 << AW) - 1];

    generate
        if (INIT_FILE != "") begin : g_init
            initial $readmemh(INIT_FILE, mem);
        end
    endgenerate

    reg [DW-1:0] q;

    always @(posedge clk) begin
        if (en) begin
            if (we)
                mem[addr] <= wdata;
            q <= mem[addr];
        end
    end

    generate
        if (RD_LATENCY >= 2) begin : g_outreg
            reg [DW-1:0] q2;

            always @(posedge clk)
                q2 <= q;

            assign rdata = q2;
        end else begin : g_no_outreg
            assign rdata = q;
        end
    endgenerate

endmodule

`default_nettype wire
