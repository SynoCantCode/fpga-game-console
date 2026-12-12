// cache_texels_tb.v: cache_texels (the texture cache's 16,384 texels, 16 read at a time) against the Python model
// (test/texture/tex_cache.py). cache_texels_check.py writes build/cache_texels/ops.hex (fills and reads, each with
// the gap before it) and expect.hex (each read's 16 texels).
// The bench does the ops in order: a fill is held until fill_done; a read is given for one clock when read_ready is 1.
// With no gaps a read goes in on every clock, and a fill comes right behind a read (it must wait for that read's
// memory clock) or a read right behind a fill.
// Checked: every read's 16 texels, exactly 3 clocks after the read went in; a fill takes 2 clocks (3 right behind a
// read); read_ready is 0 exactly while a fill is offered.
// Run it with -DCOLLISION_JUNK too: the memories return junk if a place is read on the clock it is written.
`timescale 1ns / 1ps
module cache_texels_tb;

localparam OPS = 30000;

reg clk = 0;
always #5 clk = ~clk;

reg [271:0] ops [0:OPS-1];
reg [255:0] wanted [0:OPS-1];

reg read_valid = 0, fill_valid = 0;
reg [271:0] now = 272'd0;
wire read_ready, out_valid, fill_done;
wire [255:0] out_texels;

cache_texels dut (
    .clk(clk),
    .read_valid(read_valid), .read_ready(read_ready), .slot(now[167:160]), .level(now[171:168]),
    .x0(now[39:0]), .x1(now[79:40]), .y0(now[119:80]), .y1(now[159:120]),
    .out_valid(out_valid), .out_texels(out_texels),
    .fill_valid(fill_valid), .fill_place(now[265:256]), .fill_data(now[255:0]), .fill_done(fill_done)
);

integer i, wrong = 0, reads = 0, fills = 0, fill_clocks, long_fills = 0, in_a_row = 0, longest_run = 0, pix, k;
integer due_op [0:3];                    //the read that went in 1, 2, 3 clocks ago (-1: none)
reg read_was = 0;

always @(posedge clk) begin
    //the read that went in 3 clocks ago must be out now, and nothing else
    if (out_valid !== (due_op[2] >= 0)) begin
        wrong = wrong + 1;
        if (wrong <= 5) $display("FAIL: out_valid %b, but a read went in 3 clocks ago: %b", out_valid, due_op[2] >= 0);
    end else if (out_valid && out_texels !== wanted[due_op[2]]) begin
        wrong = wrong + 1;
        if (wrong <= 5) begin
            $display("FAIL: op %0d: the texels differ from the model:", due_op[2]);
            for (pix = 0; pix < 4; pix = pix + 1)
                for (k = 0; k < 4; k = k + 1)
                    if (out_texels[64 * pix + 16 * k +: 16] !== wanted[due_op[2]][64 * pix + 16 * k +: 16])
                        $display("   pixel %0d texel %0d: got %h, the model says %h", pix, k,
                                 out_texels[64 * pix + 16 * k +: 16], wanted[due_op[2]][64 * pix + 16 * k +: 16]);
        end
    end
    due_op[2] = due_op[1]; due_op[1] = due_op[0];
    due_op[0] = (read_valid && read_ready) ? i : -1;
    if (read_valid && !read_ready) begin wrong = wrong + 1; if (wrong <= 5) $display("FAIL: the bench gave a read without read_ready"); end
    if (read_ready !== !fill_valid) begin wrong = wrong + 1; if (wrong <= 5) $display("FAIL: read_ready %b with fill_valid %b", read_ready, fill_valid); end
    if (read_valid) begin in_a_row = in_a_row + 1; if (in_a_row > longest_run) longest_run = in_a_row; end else in_a_row = 0;
    read_was <= read_valid;
end

initial begin
    $readmemh("build/cache_texels/ops.hex", ops);
    $readmemh("build/cache_texels/expect.hex", wanted);
    due_op[0] = -1; due_op[1] = -1; due_op[2] = -1;
    @(negedge clk);
    for (i = 0; i < OPS; i = i + 1) begin
        read_valid = 0; fill_valid = 0;
        case (ops[i][270:269])
            2'd1: @(negedge clk);
            2'd2: repeat (3) @(negedge clk);
            default: ;
        endcase
        now = ops[i];
        if (now[271]) begin              //a fill: held until fill_done
            fill_valid = 1;
            fill_clocks = 0;
            @(posedge clk);
            fill_clocks = 1;
            while (!fill_done) begin @(posedge clk); fill_clocks = fill_clocks + 1; end
            if (fill_clocks != 2 && fill_clocks != 3) begin
                wrong = wrong + 1;
                if (wrong <= 5) $display("FAIL: op %0d: a fill took %0d clocks", i, fill_clocks);
            end
            if (fill_clocks == 3) long_fills = long_fills + 1;
            fills = fills + 1;
            @(negedge clk);
        end else begin                   //a read: one clock
            read_valid = 1;
            reads = reads + 1;
            @(negedge clk);
        end
    end
    read_valid = 0; fill_valid = 0;
    repeat (6) @(posedge clk);
    if (wrong == 0) $display("PASSED: every check is right (%0d reads of 16 texels, %0d fills, %0d of them right behind a read; longest run of reads on clocks in a row: %0d)",
                             reads, fills, long_fills, longest_run);
    else $display("FAILED: %0d wrong", wrong);
    $finish;
end

endmodule
