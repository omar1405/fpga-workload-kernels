// -----------------------------------------------------------------------------
// fifo_fwft_ctrl: first-word-fall-through read control for a FIFO built on a
// memory with synchronous read.
//
// The memory read register (and the optional memory output register) are used
// as the output registers of the FIFO: this block only keeps one valid bit per
// register and decides when each register loads. It fetches the next item as
// soon as a register is free, so the item at the head of the FIFO is already on
// the output when the consumer asks for it, and one item can leave per clock.
//
// Parameters
//   OUT_REG   0: one register (the memory read register). m_tvalid is its
//                valid bit.
//             1: two registers (read register, then output register)
//
// Connect ram_re to the memory read enable and to the read pointer increment,
// and ram_regce to the memory output register enable.
// -----------------------------------------------------------------------------
`default_nettype none

module fifo_fwft_ctrl #(
    parameter OUT_REG = 0
) (
    input  wire clk,
    input  wire rst,

    input  wire ram_empty,   // nothing to read from the memory
    output wire ram_re,      // read the next item into the read register
    output wire ram_regce,   // move the read register to the output register

    output wire m_tvalid,
    input  wire m_tready
);

    reg v1_r;   // read register holds an item

    generate
        if (OUT_REG != 0) begin : g_two
            reg v2_r;   // output register holds an item

            assign ram_regce = v1_r && (!v2_r || m_tready);
            assign ram_re    = !ram_empty && (!v1_r || ram_regce);
            assign m_tvalid  = v2_r;

            always @(posedge clk) begin
                if (rst) begin
                    v1_r <= 1'b0;
                    v2_r <= 1'b0;
                end else begin
                    if (ram_re)
                        v1_r <= 1'b1;
                    else if (ram_regce)
                        v1_r <= 1'b0;

                    if (ram_regce)
                        v2_r <= 1'b1;
                    else if (m_tready)
                        v2_r <= 1'b0;
                end
            end
        end else begin : g_one
            assign ram_regce = 1'b0;
            assign ram_re    = !ram_empty && (!v1_r || m_tready);
            assign m_tvalid  = v1_r;

            always @(posedge clk) begin
                if (rst)
                    v1_r <= 1'b0;
                else if (ram_re)
                    v1_r <= 1'b1;
                else if (m_tready)
                    v1_r <= 1'b0;
            end
        end
    endgenerate

endmodule

`default_nettype wire
