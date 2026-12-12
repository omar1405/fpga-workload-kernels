// Testbench of graph_top (bfs or dijkstra).
//
// The memory image is written through the host port, the kernel runs with a
// trace recorder on the tap, and the whole memory is read back through the
// host port.
//
// Plusargs
//   +image=<file>   $readmemh image, +words=<n> words
//   +n= +src= +row= +col= +wgt= +out= +work= +vis=   kernel inputs
//   +dump=<file>    written: the memory after the run, one word per line
//   +trace=<file>   written: the records of the recorder, one word per line
// Prints "RESULT cycles=<n> overflow=<0|1>" or "FAIL timeout".
`timescale 1ns/1ps

module tb_graph;
    parameter KERNEL  = 0;
    parameter AW      = 12;
    parameter DW      = 32;
    parameter DELTA_W = 8;

    localparam REC_W = 2 + DELTA_W + AW + DW;

    reg clk, rst, start;
    reg  [AW-1:0] n_nodes, src, row_base, col_base, wgt_base, out_base, work_base, vis_base;
    wire          busy, done;
    wire [31:0]   cycles;
    reg           host_en, host_we;
    reg  [AW-1:0] host_addr;
    reg  [DW-1:0] host_wdata;
    wire [DW-1:0] host_rdata;
    wire          tap_en, tap_we;
    wire [AW-1:0] tap_addr;
    wire [DW-1:0] tap_wdata, tap_rdata;

    graph_top #(.KERNEL(KERNEL), .AW(AW), .DW(DW)) dut (
        .clk(clk), .rst(rst), .start(start),
        .n_nodes(n_nodes), .src(src), .row_base(row_base), .col_base(col_base), .wgt_base(wgt_base),
        .out_base(out_base), .work_base(work_base), .vis_base(vis_base),
        .busy(busy), .done(done), .cycles(cycles),
        .host_en(host_en), .host_we(host_we), .host_addr(host_addr), .host_wdata(host_wdata),
        .host_rdata(host_rdata),
        .tap_en(tap_en), .tap_we(tap_we), .tap_addr(tap_addr), .tap_wdata(tap_wdata), .tap_rdata(tap_rdata)
    );

    wire [REC_W-1:0] rec_tdata;
    wire             rec_tvalid, overflow;
    /* verilator lint_off UNUSEDSIGNAL */
    wire [31:0]      dropped;
    /* verilator lint_on UNUSEDSIGNAL */
    reg              rec_on;

    mem_trace_recorder #(.AW(AW), .DW(DW), .DELTA_W(DELTA_W), .RD_LATENCY(1), .FIFO_DEPTH(16)) u_rec (
        .clk(clk), .rst(rst), .enable(rec_on),
        .mem_en(tap_en && busy), .mem_we(tap_we), .mem_addr(tap_addr), .mem_wdata(tap_wdata),
        .mem_rdata(tap_rdata),
        .m_tdata(rec_tdata), .m_tvalid(rec_tvalid), .m_tready(1'b1),
        .overflow(overflow), .dropped(dropped)
    );

    reg [DW-1:0] image [0:(1 << AW) - 1];
    reg [1023:0] image_file, dump_file, trace_file;
    integer      words, fd, ft, k, a;

    initial clk = 1'b0;
    always #5 clk = ~clk;

    always @(posedge clk)
        if (rec_tvalid && rec_on)
            $fdisplay(ft, "%h", rec_tdata);

    initial begin
        words = 0; a = 0;
        if (!$value$plusargs("image=%s", image_file) || !$value$plusargs("dump=%s", dump_file)
                || !$value$plusargs("trace=%s", trace_file) || !$value$plusargs("words=%d", words)) begin
            $display("FAIL missing +image, +words, +dump or +trace");
            $finish;
        end
        n_nodes = 0; src = 0; row_base = 0; col_base = 0; wgt_base = 0; out_base = 0; work_base = 0; vis_base = 0;
        if ($value$plusargs("n=%d", a))    n_nodes   = a[AW-1:0];
        if ($value$plusargs("src=%d", a))  src       = a[AW-1:0];
        if ($value$plusargs("row=%d", a))  row_base  = a[AW-1:0];
        if ($value$plusargs("col=%d", a))  col_base  = a[AW-1:0];
        if ($value$plusargs("wgt=%d", a))  wgt_base  = a[AW-1:0];
        if ($value$plusargs("out=%d", a))  out_base  = a[AW-1:0];
        if ($value$plusargs("work=%d", a)) work_base = a[AW-1:0];
        if ($value$plusargs("vis=%d", a))  vis_base  = a[AW-1:0];
        $readmemh(image_file, image, 0, words - 1);
        ft = $fopen(trace_file, "w");
        rst = 1'b1; start = 1'b0; host_en = 1'b0; host_we = 1'b0; host_addr = 0; host_wdata = 0; rec_on = 1'b0;
        repeat (4) @(negedge clk);
        rst = 1'b0;
        // load every word: the regions the kernel writes are zero in the image
        for (k = 0; k < (1 << AW); k = k + 1) begin
            @(negedge clk);
            host_en = 1'b1; host_we = 1'b1; host_addr = k[AW-1:0];
            host_wdata = (k < words) ? image[k] : {DW{1'b0}};
        end
        @(negedge clk);
        host_en = 1'b0; host_we = 1'b0;
        rec_on = 1'b1;
        @(negedge clk);
        start = 1'b1;
        @(negedge clk);
        start = 1'b0;
        wait (done);
        repeat (8) @(negedge clk);       // the last records leave the recorder
        rec_on = 1'b0;
        $fclose(ft);
        fd = $fopen(dump_file, "w");
        for (k = 0; k < words; k = k + 1) begin
            @(negedge clk);
            host_en = 1'b1; host_we = 1'b0; host_addr = k[AW-1:0];
            @(negedge clk);
            host_en = 1'b0;
            $fdisplay(fd, "%h", host_rdata);
        end
        $fclose(fd);
        $display("RESULT cycles=%0d overflow=%0d", cycles, overflow);
        $finish;
    end

    initial begin
        #2000000000;
        $display("FAIL timeout");
        $finish;
    end
endmodule
