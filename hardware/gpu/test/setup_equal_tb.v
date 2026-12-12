// setup_equal_tb.v (2026-11-17)
// IS GOWIN'S NETLIST OF SETUP THE SAME CIRCUIT AS THE VERILOG? The plain Verilog setup and Gowin's netlist of it (its
// modules renamed with "_net" at the end by tools/part_netlist_check.py) stand side by side, get exactly the same
// inputs, and EVERY output is compared on EVERY clock: the whole card as it is written to memory (all 512 bits, in its
// two bursts: edges, depth, colours, texture planes), its address, the card number and box for binning, the
// handshakes and the counters.
// Why: setup's netlist test (setup_texture_tb) reads only some of the card; and on 2026-11-17 a build drew almost
// nothing on the board while every Verilog test passed.
// The stimulus: frames of random triangles (on the screen, partly off it, far off it, facing away, without area;
// one colour or three; plain, fogged, textured), memory granting and binning taking at random.
// It runs only through tools/part_netlist_check.py (Verilator, two-state: every register starts at 0 in both).
`timescale 1ns / 1ps

module setup_equal_tb;

    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;

    reg frame_begin = 0, frame_end = 0;
    reg [24:0] cards_start = 0;
    reg tri_valid = 0;
    reg signed [15:0] x0 = 0, y0 = 0, x1 = 0, y1 = 0, x2 = 0, y2 = 0;
    reg [31:0] z0 = 0, z1 = 0, z2 = 0;
    reg [95:0] colour = 0;
    reg [3:0] switches = 0;
    reg fogged = 0, textured = 0;
    reg [7:0] texture_slot = 0;
    reg [191:0] uvs = 0;
    reg card_ready = 0, mem_grant = 0;

    // every output of one setup in one row of bits, in this order (the names below, for the report)
    localparam OUTS = 4 + 17 + 96 + 2 + 17 + 64 + 1 + 3 + 29 + 256 + 32;
    wire [OUTS-1:0] a, b;                     // a = the Verilog, b = Gowin's netlist

`define SETUP_PORTS(o) ( \
        .clk(clk), .reset(reset), .frame_begin(frame_begin), .cards_start(cards_start), .frame_end(frame_end), \
        .frame_flushed(o[0]), .busy(o[1]), .overflow(o[2]), .tri_ready(o[3]), .cards_made(o[4 +: 17]), \
        .dropped_back(o[21 +: 32]), .dropped_flat(o[53 +: 32]), .dropped_off_screen(o[85 +: 32]), \
        .tri_valid(tri_valid), .x0(x0), .y0(y0), .x1(x1), .y1(y1), .x2(x2), .y2(y2), .z0(z0), .z1(z1), .z2(z2), \
        .colour(colour), .switches(switches), .blend(texture_slot[1:0]), .fogged(fogged), .textured(textured), .texture_slot(texture_slot), \
        .uvs(uvs), \
        .card_valid(o[117]), .card_ready(card_ready), .card_number(o[119 +: 17]), \
        .box_left(o[136 +: 16]), .box_right(o[152 +: 16]), .box_top(o[168 +: 16]), .box_bottom(o[184 +: 16]), \
        .mem_req(o[200]), .mem_cmd(o[201 +: 3]), .mem_addr(o[204 +: 29]), .mem_wr_data(o[233 +: 256]), \
        .mem_wr_mask(o[489 +: 32]), .mem_grant(mem_grant))

    setup verilog `SETUP_PORTS(a);
    setup_net netlist `SETUP_PORTS(b);
    assign a[118] = 1'b0;                     //(a bit of the row no output uses)
    assign b[118] = 1'b0;

    function [8*20-1:0] name_of(input integer bit_at);
        name_of = (bit_at == 0) ? "frame_flushed" : (bit_at == 1) ? "busy" : (bit_at == 2) ? "overflow" :
                  (bit_at == 3) ? "tri_ready" : (bit_at < 21) ? "cards_made" : (bit_at < 53) ? "dropped_back" :
                  (bit_at < 85) ? "dropped_flat" : (bit_at < 117) ? "dropped_off_screen" : (bit_at == 117) ? "card_valid" :
                  (bit_at < 136) ? "card_number" : (bit_at < 152) ? "box_left" : (bit_at < 168) ? "box_right" :
                  (bit_at < 184) ? "box_top" : (bit_at < 200) ? "box_bottom" : (bit_at == 200) ? "mem_req" :
                  (bit_at < 204) ? "mem_cmd" : (bit_at < 233) ? "mem_addr" : (bit_at < 489) ? "mem_wr_data" :
                  "mem_wr_mask";
    endfunction

    integer clocks = 0, different_clocks = 0, bursts = 0, cards = 0, n, first_bit, last_bit;
    always @(posedge clk) begin
        mem_grant <= ($urandom & 3) != 0;
        card_ready <= ($urandom & 3) == 0;
        if (!reset) begin
            clocks = clocks + 1;
            if (a !== b) begin
                different_clocks = different_clocks + 1;
                if (different_clocks <= 8) begin
                    first_bit = 0;  last_bit = 0;
                    for (n = OUTS - 1; n >= 0; n = n - 1) if (a[n] !== b[n]) first_bit = n;
                    for (n = 0; n < OUTS; n = n + 1) if (a[n] !== b[n]) last_bit = n;
                    $display("  different at %0t, bits %0d (in %0s) to %0d (in %0s; mem_wr_data starts at 233), req %b addr %h",
                             $time, first_bit, name_of(first_bit), last_bit, name_of(last_bit), a[200], a[204 +: 29]);
                    $display("     Verilog data %h", a[233 +: 256]);
                    $display("     netlist data %h", b[233 +: 256]);
                end
            end
            if (a[200] && mem_grant) bursts = bursts + 1;
            if (a[117] && card_ready) cards = cards + 1;
        end
    end

    // a random screen position in 1/16 pixel: mostly on the 1280 x 720 screen, now and then around it or far off
    function signed [15:0] place(input integer size);
        integer kind;
        begin
            kind = $urandom % 16;
            place = (kind == 0) ? $signed($urandom % 60000) - 30000 :
                    (kind < 3) ? $signed($urandom % (size * 2)) - size / 2 : $urandom % size;
        end
    endfunction

    localparam FRAMES = 12, PER_FRAME = 500;
    integer f, i, near_by, ticks;
    initial begin
        $display("setup, Verilog against Gowin's netlist: %0d frames of %0d random triangles, every output on every clock",
                 FRAMES, PER_FRAME);
        repeat (3) @(posedge clk);
        #1 reset = 0;
        for (f = 0; f < FRAMES; f = f + 1) begin
            @(posedge clk); #1 frame_begin = 1;  cards_start = $urandom;
            @(posedge clk); #1 frame_begin = 0;
            for (i = 0; i < PER_FRAME; i = i + 1) begin
                x0 = place(20480);  y0 = place(11520);
                // most triangles small (as a scene's), some of any size
                near_by = ($urandom % 4 == 0) ? 0 : 16 << ($urandom % 9);
                if (near_by != 0) begin
                    x1 = x0 + $signed($urandom % (2 * near_by)) - near_by;  y1 = y0 + $signed($urandom % (2 * near_by)) - near_by;
                    x2 = x0 + $signed($urandom % (2 * near_by)) - near_by;  y2 = y0 + $signed($urandom % (2 * near_by)) - near_by;
                end else begin
                    x1 = place(20480);  y1 = place(11520);  x2 = place(20480);  y2 = place(11520);
                end
                if ($urandom % 40 == 0) begin x2 = x1;  y2 = y1; end           //no area
                z0 = $urandom;  z1 = $urandom;  z2 = $urandom;
                if ($urandom % 4 == 0) begin z0 = z0 >> ($urandom % 24);  z1 = z0 + $urandom % 4096;  z2 = z0 + $urandom % 4096; end
                colour = {$urandom, $urandom, $urandom};
                if ($urandom % 2 == 0) colour = {3{colour[31:0]}};             //one colour (a flat triangle)
                switches = $urandom;
                if ($urandom % 2 == 0) switches = 4'b0111;
                fogged = $urandom;  textured = $urandom;  texture_slot = $urandom;
                uvs = {$urandom, $urandom, $urandom, $urandom, $urandom, $urandom};
                if ($urandom % 2 == 0) uvs = uvs & {6{32'h0003_FFFF}};         //(inside a 1024 texture)
                tri_valid = 1;
                @(posedge clk);
                while (!a[3]) @(posedge clk);
                #1;
                if ($urandom % 3 == 0) begin
                    tri_valid = 0;
                    repeat (1 + $urandom % 40) @(posedge clk);
                    #1;
                end
            end
            tri_valid = 0;
            @(posedge clk); #1 frame_end = 1;
            @(posedge clk); #1 frame_end = 0;
            ticks = 0;
            while (!a[0] && ticks < 200000) begin @(posedge clk); ticks = ticks + 1; end
            if (ticks == 200000) begin $display("  FAIL  frame %0d never flushed", f);  different_clocks = different_clocks + 1; end
            repeat (20) @(posedge clk);
        end
        $display("Results: %0d clocks compared, %0d cards handed to binning, %0d bursts written; dropped: %0d back, %0d flat, %0d off the screen",
                 clocks, cards, bursts, a[21 +: 32], a[53 +: 32], a[85 +: 32]);
        $display("  clocks where an output is different: %0d", different_clocks);
        if (different_clocks == 0 && cards > FRAMES * PER_FRAME / 8 && bursts >= 2 * cards)
            $display("PASSED: every check is right");
        else
            $display("FAILED");
        $finish;
    end

endmodule
