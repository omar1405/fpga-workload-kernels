// Testbench of sdp_top (merge_sort or histogram).
//
// The memory image is written through the host port, the kernel runs with one
// trace recorder on each RAM port, and the memory is read back through the
// host port. For the histogram the values come from a file, with idle clocks
// at random when +stall is given.
//
// Plusargs
//   +image=<file>    $readmemh image of the first +words words (merge_sort: the keys)
//   +n=<n>           merge_sort: number of keys; histogram: number of values
//   +values=<file>   histogram: one value per line
//   +stall=<0..255>  histogram: chance in 1/256 of an idle clock between values
//   +dump=<file> +dump_words=<n>   written: the memory after the run
//   +rd_trace=<file> +wr_trace=<file>   written: the records of the two recorders
// Prints "RESULT cycles= upper= overflow= rd_first= wr_first=" or "FAIL timeout".
`timescale 1ns/1ps

module tb_sdp;
    parameter KERNEL  = 0;
    parameter AW      = 12;
    parameter DW      = 32;
    parameter DELTA_W = 8;
    parameter NV      = 65536;       // most histogram values

    localparam REC_W = 2 + DELTA_W + AW + DW;

    reg clk, rst, start;
    reg  [AW-1:0] n_keys;
    reg  [AW-1:0] s_tdata;
    reg           s_tvalid, s_tlast;
    wire          s_tready;
    wire          busy, done, sorted_upper;
    wire [31:0]   cycles;
    reg           host_en, host_we;
    reg  [AW-1:0] host_addr;
    reg  [DW-1:0] host_wdata;
    wire [DW-1:0] host_rdata;
    wire          tap_rd_en, tap_wr_en;
    wire [AW-1:0] tap_rd_addr, tap_wr_addr;
    wire [DW-1:0] tap_rd_data, tap_wr_data;

    sdp_top #(.KERNEL(KERNEL), .AW(AW), .DW(DW)) dut (
        .clk(clk), .rst(rst), .start(start), .n_keys(n_keys),
        .s_tdata(s_tdata), .s_tvalid(s_tvalid), .s_tready(s_tready), .s_tlast(s_tlast),
        .busy(busy), .done(done), .sorted_upper(sorted_upper), .cycles(cycles),
        .host_en(host_en), .host_we(host_we), .host_addr(host_addr), .host_wdata(host_wdata),
        .host_rdata(host_rdata),
        .tap_rd_en(tap_rd_en), .tap_rd_addr(tap_rd_addr), .tap_rd_data(tap_rd_data),
        .tap_wr_en(tap_wr_en), .tap_wr_addr(tap_wr_addr), .tap_wr_data(tap_wr_data)
    );

    wire [REC_W-1:0] rrec, wrec;
    wire             rrec_v, wrec_v, r_ovf, w_ovf;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [31:0]      r_drop, w_drop;
    /* verilator lint_on UNUSEDSIGNAL */
    reg              rec_on;

    mem_trace_recorder #(.AW(AW), .DW(DW), .DELTA_W(DELTA_W), .RD_LATENCY(1), .FIFO_DEPTH(16)) u_rec_rd (
        .clk(clk), .rst(rst), .enable(rec_on),
        .mem_en(tap_rd_en && busy), .mem_we(1'b0), .mem_addr(tap_rd_addr), .mem_wdata({DW{1'b0}}),
        .mem_rdata(tap_rd_data),
        .m_tdata(rrec), .m_tvalid(rrec_v), .m_tready(1'b1), .overflow(r_ovf), .dropped(r_drop)
    );

    mem_trace_recorder #(.AW(AW), .DW(DW), .DELTA_W(DELTA_W), .RD_LATENCY(1), .FIFO_DEPTH(16)) u_rec_wr (
        .clk(clk), .rst(rst), .enable(rec_on),
        .mem_en(tap_wr_en && busy), .mem_we(1'b1), .mem_addr(tap_wr_addr), .mem_wdata(tap_wr_data),
        .mem_rdata({DW{1'b0}}),
        .m_tdata(wrec), .m_tvalid(wrec_v), .m_tready(1'b1), .overflow(w_ovf), .dropped(w_drop)
    );

    reg [DW-1:0] image [0:(1 << AW) - 1];
    reg [AW-1:0] values [0:NV-1];
    reg [1023:0] image_file, values_file, dump_file, rd_file, wr_file;
    reg [DW+31:0] kw;
    integer      words, n, stall, dump_words, fd, fr, fw, k, vi, seed, t, rd_first, wr_first;
    reg          taken;

    initial clk = 1'b0;
    always #5 clk = ~clk;

    always @(posedge clk) begin
        if (rrec_v && rec_on) $fdisplay(fr, "%h", rrec);
        if (wrec_v && rec_on) $fdisplay(fw, "%h", wrec);
        if (busy) begin
            t = t + 1;
            if (tap_rd_en && rd_first < 0) rd_first = t;
            if (tap_wr_en && wr_first < 0) wr_first = t;
        end
        taken = s_tvalid && s_tready;
    end

    // histogram source
    always @(negedge clk) begin
        if (rst || KERNEL == 0) begin
            s_tvalid <= 1'b0;
        end else if (!s_tvalid || taken) begin
            if (vi < n && busy && (($random(seed) & 255) >= stall)) begin
                s_tvalid <= 1'b1;
                s_tdata  <= values[vi];
                s_tlast  <= (vi == n - 1);
                vi = vi + 1;
            end else begin
                s_tvalid <= 1'b0;
            end
        end
    end

    initial begin
        words = 0; n = 0; stall = 0; dump_words = 0; vi = 0; seed = 5; t = 0; rd_first = -1; wr_first = -1;
        taken = 1'b0; s_tvalid = 1'b0; s_tdata = 0; s_tlast = 1'b0;
        if (!$value$plusargs("dump=%s", dump_file) || !$value$plusargs("dump_words=%d", dump_words)
                || !$value$plusargs("rd_trace=%s", rd_file) || !$value$plusargs("wr_trace=%s", wr_file)
                || !$value$plusargs("n=%d", n)) begin
            $display("FAIL missing +dump, +dump_words, +rd_trace, +wr_trace or +n");
            $finish;
        end
        if ($value$plusargs("stall=%d", stall)) begin end
        if ($value$plusargs("image=%s", image_file) && $value$plusargs("words=%d", words) && words > 0)
            $readmemh(image_file, image, 0, words - 1);
        if (KERNEL != 0 && $value$plusargs("values=%s", values_file))
            $readmemh(values_file, values, 0, n - 1);
        n_keys = n[AW-1:0];
        fr = $fopen(rd_file, "w");
        fw = $fopen(wr_file, "w");
        rst = 1'b1; start = 1'b0; host_en = 1'b0; host_we = 1'b0; host_addr = 0; host_wdata = 0; rec_on = 1'b0;
        repeat (4) @(negedge clk);
        rst = 1'b0;
        // Load the image; the rest of the memory gets a pattern, so that a
        // kernel that reads a word it should not have read is caught.
        for (k = 0; k < (1 << AW); k = k + 1) begin
            @(negedge clk);
            host_en = 1'b1; host_we = 1'b1; host_addr = k[AW-1:0];
            kw = k;
            host_wdata = (k < words) ? image[k] : ~kw[DW-1:0];
        end
        @(negedge clk);
        host_en = 1'b0; host_we = 1'b0;
        rec_on = 1'b1;
        @(negedge clk);
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;
        wait (done);
        repeat (8) @(negedge clk);
        rec_on = 1'b0;
        $fclose(fr);
        $fclose(fw);
        fd = $fopen(dump_file, "w");
        for (k = 0; k < dump_words; k = k + 1) begin
            @(negedge clk);
            host_en = 1'b1; host_we = 1'b0; host_addr = k[AW-1:0];
            @(negedge clk);
            host_en = 1'b0;
            $fdisplay(fd, "%h", host_rdata);
        end
        $fclose(fd);
        $display("RESULT cycles=%0d upper=%0d overflow=%0d rd_first=%0d wr_first=%0d",
                 cycles, sorted_upper, r_ovf | w_ovf, rd_first, wr_first);
        $finish;
    end

    initial begin
        #2000000000;
        $display("FAIL timeout");
        $finish;
    end
endmodule
