// blend_tb.v (2026-11-19): blend.v alone against the model (test/blend/blend_model.py), bit for bit.
// test/blend/blend_check.py writes build/blend/: init.hex (the tile's colours at the start), in.hex (a quad or nothing
// for each of 60,000 clocks), out.hex (the write that must come out for each clock's quad), final.hex (the tile at the
// end). The bench is the tile memory's drawing side: 8 colour banks (tile_bank.v: one per sample slot), read and
// written by blend.v as in the GPU.
// Checked:
//   1. every write: on the clock exactly 4 after its quad went in, and only then: the quad number, which slots, and
//      each written slot's colour = the model's (so every quad mixed over one 1, 2, 3, 4 clocks before it is right:
//      the forwarding);
//   2. "busy" = 1 exactly while a quad is on its way (the 4 clocks after it went in), 0 otherwise;
//   3. at the end the banks hold the model's tile, all 512 quads x 8 slots.
// Run it with -DCOLLISION_JUNK too (tile_bank.v then answers a read of the place being written with junk, as the chip
// may), and with -P blend_tb.DIRECT=0 on a list made with blend_check.py's gap = 1.
`timescale 1ns / 1ps
module blend_tb;

    parameter DIRECT = 1;
    localparam CLOCKS = 60000;

    reg clk = 0;
    always #5 clk = ~clk;

    reg [147:0] cases [0:CLOCKS-1];
    reg [273:0] answers [0:CLOCKS-1];
    reg [255:0] tile_start [0:511];
    reg [255:0] tile_end [0:511];

    reg reset = 1;
    reg [147:0] now = 148'd0;                    //this clock's quad: {mode, enable, quad, colours}
    wire [9:0] read_quad, write_quad;
    wire [7:0] write_enable;
    wire [255:0] read_colour, write_colour;
    wire busy;

    blend #(.DIRECT(DIRECT)) dut (
        .clk(clk), .reset(reset),
        .in_enable(now[145:138]), .in_quad(now[137:128]), .in_colours(now[127:0]), .in_mode(now[147:146]),
        .read_quad(read_quad), .read_colour(read_colour),
        .write_quad(write_quad), .write_enable(write_enable), .write_colour(write_colour), .busy(busy));

    //===== the 8 colour banks; the bench itself fills them at the start and reads them at the end =====
    reg filling = 1, looking = 0;
    reg [8:0] bench_quad = 0;
    reg [255:0] bench_colour = 0;
    genvar l;
    generate
        for (l = 0; l < 8; l = l + 1) begin : slot
            tile_bank bank (
                .clk(clk),
                .write_enable(filling ? 1'b1 : write_enable[l]),
                .write_address(filling ? bench_quad : write_quad[8:0]),
                .write_data(filling ? bench_colour[l * 32 +: 32] : write_colour[l * 32 +: 32]),
                .read_address(looking ? bench_quad : read_quad[8:0]),
                .read_data(read_colour[l * 32 +: 32]));
        end
    endgenerate

    //===== the checks, on every clock =====
    integer i, t, wrong = 0, writes = 0, clock = 0;
    integer on_the_way [0:3];                    //the list's clock whose quad went in 1, 2, 3, 4 clocks ago (-1: nothing)
    integer applied = -1;                        //the list's clock on the inputs now (-1: nothing)
    reg [273:0] want;
    reg busy_wanted;
    initial for (i = 0; i < 4; i = i + 1) on_the_way[i] = -1;
    always @(posedge clk) begin
        clock = clock + 1;
        //the quad that went in 4 clocks ago is being written now (or nothing is)
        want = (on_the_way[3] >= 0) ? answers[on_the_way[3]] : 274'd0;
        if (!filling && !looking) begin
            if (write_enable !== want[263:256]) begin
                wrong = wrong + 1;
                if (wrong <= 8) $display("FAIL: clock %0d (the list's %0d): the slots written are %b, the model's %b", clock, on_the_way[3], write_enable, want[263:256]);
            end else if (write_enable != 0) begin
                writes = writes + 1;
                if (write_quad !== want[273:264]) begin
                    wrong = wrong + 1;
                    if (wrong <= 8) $display("FAIL: the list's %0d: quad %0d written, the model's %0d", on_the_way[3], write_quad, want[273:264]);
                end
                for (t = 0; t < 8; t = t + 1)
                    if (write_enable[t] && write_colour[t * 32 +: 32] !== want[t * 32 +: 32]) begin
                        wrong = wrong + 1;
                        if (wrong <= 8) $display("FAIL: the list's %0d, quad %0d slot %0d: %h written, the model's %h", on_the_way[3], write_quad, t,
                                                 write_colour[t * 32 +: 32], want[t * 32 +: 32]);
                    end
            end
            busy_wanted = 0;
            for (t = 0; t < 4; t = t + 1)
                if (on_the_way[t] >= 0 && answers[on_the_way[t]][263:256] != 0) busy_wanted = 1;
            if (busy !== busy_wanted) begin
                wrong = wrong + 1;
                if (wrong <= 8) $display("FAIL: clock %0d: busy is %b, must be %b", clock, busy, busy_wanted);
            end
        end
        on_the_way[3] = on_the_way[2];  on_the_way[2] = on_the_way[1];  on_the_way[1] = on_the_way[0];
        on_the_way[0] = applied;
    end

    //===== the run (inputs change on the falling edge) =====
    initial begin
        $readmemh("build/blend/in.hex", cases);
        $readmemh("build/blend/out.hex", answers);
        $readmemh("build/blend/init.hex", tile_start);
        $readmemh("build/blend/final.hex", tile_end);
        //the tile as it is before anything is drawn
        for (i = 0; i < 512; i = i + 1) begin
            @(negedge clk);
            bench_quad = i;  bench_colour = tile_start[i];
        end
        @(negedge clk);  filling = 0;  reset = 0;
        //the list
        for (i = 0; i < CLOCKS; i = i + 1) begin
            now = cases[i];  applied = i;
            @(negedge clk);
        end
        now = 148'd0;  applied = -1;
        repeat (10) @(negedge clk);
        //the tile at the end
        looking = 1;
        for (i = 0; i < 512; i = i + 1) begin
            bench_quad = i;
            @(negedge clk);
            if (read_colour !== tile_end[i]) begin
                wrong = wrong + 1;
                if (wrong <= 8) $display("FAIL: at the end quad %0d holds %h, the model's %h", i, read_colour, tile_end[i]);
            end
        end
        $display("%0d clocks, %0d writes compared with the model, the tile's 512 quads at the end; %0d wrong", CLOCKS, writes, wrong);
        if (wrong == 0 && writes > 30000) $display("PASSED: every check is right");
        else $display("FAILED: %0d wrong, %0d writes", wrong, writes);
        $finish;
    end

endmodule
