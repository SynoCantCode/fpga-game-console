// projection_equal_tb.v (2026-11-17)
// IS GOWIN'S NETLIST OF PROJECTION THE SAME CIRCUIT AS THE VERILOG? The plain Verilog projection and Gowin's netlist of
// it (its modules renamed with "_net" at the end by tools/part_netlist_check.py) stand side by side, get exactly the
// same inputs, and EVERY output is compared on EVERY clock: the screen x, y and depth of the 3 corners, the colours,
// the switches, the texture numbers, the handshakes and the counters.
// (2026-11-18, clipping: the corners that are far or behind the camera now send their triangles through the clipper
// (clipper.v is inside projection, so it is in the netlist too) and back into the line: compared the same way.)
// Why: projection's other tests check the colours only, never the screen x, y, z; and on 2026-11-17 a build drew
// almost nothing on the board while every Verilog test passed (as with lighting's two DSP products the same day).
// The stimulus: random matrices (turned, sized, moved 3 - 40 units away), random corners (some behind the camera, some
// far off the screen), lit and unlit triangles, SUN LIGHTS, LAMPS and lamp-table rows, setup taking at random with
// busy stretches (so the line stops), pauses between triangles.
// (2026-11-20, REFLECTIONS: a random REFLECT kind with every triangle (lit ones reflect: the light unit's u, v go to
// setup and the clipper instead of the record's), REFLECT SETUP now and then with the SUN LIGHTS; reflect_ready compared.)
// It runs only through tools/part_netlist_check.py (Verilator, two-state: every register starts at 0 in both).
`timescale 1ns / 1ps

module projection_equal_tb;

    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;

    reg [15:0] focal = 16'd738;
    reg [31:0] near = 32'h0001_0000;
    reg [20:0] side_k = 21'd120415;           // (clipping, 2026-11-18) the side limits for the zoom: 88,866,816 / focal
    reg matrix_valid = 0;
    reg [415:0] matrix = 0;
    reg tri_valid = 0;
    reg [287:0] corners = 0;
    reg [95:0] colour_in = 0;
    reg [3:0] switches_in = 0;
    reg [89:0] normals_in = 0;
    reg lit_in = 0, fogged_in = 0, textured_in = 0;
    reg [7:0] texture_slot_in = 0;
    reg [191:0] uvs_in = 0;
    reg lights_valid = 0;
    reg [311:0] lights = 0;
    reg lamps_valid = 0;
    reg [255:0] lamps = 0;
    reg [1:0] lamp_table_write = 0;
    reg [7:0] lamp_table_row = 0;
    reg [15:0] lamp_table_word = 0;
    reg [1:0] shine_in = 0;                   // (shine, 2026-11-18) a random shine kind with every triangle
    reg [1:0] shine_table_write = 0;          //   and the 3 kinds' tables and strengths, random, written while nothing is drawn
    reg [10:0] shine_table_row = 0;
    reg [15:0] shine_table_word = 0;
    reg out_ready = 0;
    reg [1:0] reflect_in = 0;                 // (reflections, 2026-11-20) a random reflect kind with every triangle
    reg reflect_valid = 0;                    //   and REFLECT SETUP (a random frame, slots, picture size) now and then
    reg [171:0] reflect_setup = 0;

    // every output of one projection in one row of bits, in this order (the names below, for the report)
    localparam OUTS = 4 + 1 + 96 + 96 + 96 + 4 + 1 + 1 + 8 + 192 + 1 + 32 + 32 + 32 + 2 + 1;  // (+ 2: the blend mode, 2026-11-19; + 1: reflect_ready, 2026-11-20)
    wire [OUTS-1:0] a, b;                     // a = the Verilog, b = Gowin's netlist

`define PROJECTION_PORTS(o) ( \
        .clk(clk), .reset(reset), .focal(focal), .near(near), .side_k(side_k), \
        .matrix_valid(matrix_valid), .matrix_ready(o[0]), .matrix(matrix), \
        .tri_valid(tri_valid), .tri_ready(o[1]), .corners(corners), .colour_in(colour_in), .switches_in(switches_in), \
        .normals_in(normals_in), .lit_in(lit_in), .shine_in(shine_in), .fogged_in(fogged_in), .textured_in(textured_in), \
        .texture_slot_in(texture_slot_in), .uvs_in(uvs_in), .blend_in(uvs_in[1:0]), \
        .lights_valid(lights_valid), .lights_ready(o[2]), .lights(lights), \
        .lamps_valid(lamps_valid), .lamps_ready(o[3]), .lamps(lamps), \
        .lamp_table_write(lamp_table_write), .lamp_table_row(lamp_table_row), .lamp_table_word(lamp_table_word),         .shine_table_write(shine_table_write), .shine_table_row(shine_table_row), .shine_table_word(shine_table_word), \
        .out_valid(o[4]), .out_ready(out_ready), \
        .x0(o[5 +: 16]), .y0(o[21 +: 16]), .x1(o[37 +: 16]), .y1(o[53 +: 16]), .x2(o[69 +: 16]), .y2(o[85 +: 16]), \
        .z0(o[101 +: 32]), .z1(o[133 +: 32]), .z2(o[165 +: 32]), .colour(o[197 +: 96]), .switches(o[293 +: 4]), \
        .fogged(o[297]), .textured(o[298]), .texture_slot(o[299 +: 8]), .uvs(o[307 +: 192]), .busy(o[499]), \
        .dropped_near(o[500 +: 32]), .dropped_too_far_out(o[532 +: 32]), .clip_lost(o[564 +: 32]), .blend(o[596 +: 2]), \
        .reflect_in(reflect_in), .reflect_valid(reflect_valid), .reflect_ready(o[598]), .reflect_setup(reflect_setup))

    projection verilog `PROJECTION_PORTS(a);
    projection_net netlist `PROJECTION_PORTS(b);

    // which output a bit of the row belongs to (for the report)
    function [8*20-1:0] name_of(input integer bit_at);
        name_of = (bit_at == 0) ? "matrix_ready" : (bit_at == 1) ? "tri_ready" : (bit_at == 2) ? "lights_ready" :
                  (bit_at == 3) ? "lamps_ready" : (bit_at == 4) ? "out_valid" :
                  (bit_at < 21) ? "x0" : (bit_at < 37) ? "y0" : (bit_at < 53) ? "x1" : (bit_at < 69) ? "y1" :
                  (bit_at < 85) ? "x2" : (bit_at < 101) ? "y2" : (bit_at < 133) ? "z0" : (bit_at < 165) ? "z1" :
                  (bit_at < 197) ? "z2" : (bit_at < 293) ? "colour" : (bit_at < 297) ? "switches" :
                  (bit_at == 297) ? "fogged" : (bit_at == 298) ? "textured" : (bit_at < 307) ? "texture_slot" :
                  (bit_at < 499) ? "uvs" : (bit_at == 499) ? "busy" : (bit_at < 532) ? "dropped_near" :
                  (bit_at < 564) ? "dropped_too_far_out" : (bit_at < 596) ? "clip_lost" : (bit_at < 598) ? "blend" : "reflect_ready";
    endfunction

    integer clocks = 0, different_clocks = 0, triangles_out = 0, stalls = 0, lit_out = 0, on_screen = 0, n;
    integer first_bit;
    integer setup_busy = 0;
    always @(posedge clk) begin
        // setup's side: takes at random moments, busy for a while now and then (the line then stops)
        if (setup_busy != 0) begin setup_busy <= setup_busy - 1; out_ready <= 0; end
        else begin out_ready <= ($urandom % 3 != 0); if ($urandom % 16 == 0) setup_busy <= 8 + $urandom % 32; end
        if (!reset) begin
            clocks = clocks + 1;
            if (a !== b) begin
                different_clocks = different_clocks + 1;
                if (different_clocks <= 8) begin
                    first_bit = 0;
                    for (n = OUTS - 1; n >= 0; n = n - 1) if (a[n] !== b[n]) first_bit = n;
                    $display("  different at %0t, first in %0s: Verilog x,y %0d,%0d %0d,%0d %0d,%0d z %h %h %h colour %h valid %b",
                             $time, name_of(first_bit), $signed(a[5 +: 16]), $signed(a[21 +: 16]), $signed(a[37 +: 16]),
                             $signed(a[53 +: 16]), $signed(a[69 +: 16]), $signed(a[85 +: 16]), a[101 +: 32], a[133 +: 32],
                             a[165 +: 32], a[197 +: 96], a[4]);
                    $display("                                  netlist x,y %0d,%0d %0d,%0d %0d,%0d z %h %h %h colour %h valid %b",
                             $signed(b[5 +: 16]), $signed(b[21 +: 16]), $signed(b[37 +: 16]),
                             $signed(b[53 +: 16]), $signed(b[69 +: 16]), $signed(b[85 +: 16]), b[101 +: 32], b[133 +: 32],
                             b[165 +: 32], b[197 +: 96], b[4]);
                end
            end
            if (a[4] && out_ready) begin
                triangles_out = triangles_out + 1;
                if ($signed(a[5 +: 16]) >= 0 && $signed(a[5 +: 16]) < 20480 && $signed(a[21 +: 16]) >= 0 && $signed(a[21 +: 16]) < 11520)
                    on_screen = on_screen + 1;
            end
            if (a[4] && !out_ready) stalls = stalls + 1;
        end
    end

    function [31:0] q16_random(input integer low, input integer high);     // a random Q16.16 between low and high units
        q16_random = low * 65536 + $urandom % ((high - low) * 65536);
    endfunction

    task new_matrix;
        integer e;
        begin
            tri_valid = 0;
            // the turn-and-size entries: -1.5 .. +1.5 (now and then up to 8 times bigger); the move: 3 - 40 away
            for (e = 0; e < 12; e = e + 1)
                matrix[e * 32 +: 32] = ($urandom % 8 == 0) ? q16_random(-8, 8) : $signed(q16_random(-3, 3)) / 2;
            matrix[3 * 32 +: 32] = q16_random(-4, 4);
            matrix[7 * 32 +: 32] = q16_random(-3, 3);
            matrix[11 * 32 +: 32] = q16_random(3, 40);
            matrix[415:384] = q16_random(0, 2);
            matrix_valid = 1;
            @(posedge clk);
            while (!a[0]) @(posedge clk);
            #1;
            matrix_valid = 0;
        end
    endtask

    task new_lights;
        integer e;
        begin
            tri_valid = 0;
            for (e = 0; e < 10; e = e + 1) lights[e * 32 +: 32] = $urandom;
            lights_valid = 1;
            @(posedge clk);
            while (!a[2]) @(posedge clk);
            #1;
            lights_valid = 0;
            for (e = 0; e < 2; e = e + 1) begin
                lamps[e * 128 +: 32] = q16_random(-6, 6);
                lamps[e * 128 + 32 +: 32] = q16_random(-6, 6);
                lamps[e * 128 + 64 +: 32] = q16_random(2, 30);
                lamps[e * 128 + 96 +: 32] = $urandom;
            end
            lamps_valid = 1;
            @(posedge clk);
            while (!a[3]) @(posedge clk);
            #1;
            lamps_valid = 0;
            // (2026-11-20) REFLECT SETUP: a random frame (Q1.14 entries of every size), slots and picture size 3 .. 10
            for (e = 0; e < 9; e = e + 1) reflect_setup[e * 16 +: 16] = ($urandom % 4 == 0) ? $urandom : ($signed($urandom % 32768) - 16384);
            reflect_setup[167:144] = $urandom;
            reflect_setup[171:168] = 3 + $urandom % 8;
            reflect_valid = 1;
            @(posedge clk);
            while (!a[598]) @(posedge clk);
            #1;
            reflect_valid = 0;
        end
    endtask

    localparam N = 6000;
    integer i, k;
    initial begin
        $display("projection, Verilog against Gowin's netlist: %0d random triangles, every output on every clock", N);
        repeat (3) @(posedge clk);
        #1 reset = 0;
        // the lamps' fade tables (written while nothing is drawn)
        for (i = 0; i < 512; i = i + 1) begin
            lamp_table_write = (i < 256) ? 2'b01 : 2'b10;  lamp_table_row = i;  lamp_table_word = $urandom;
            @(posedge clk); #1;
        end
        lamp_table_write = 0;
        // (shine, 2026-11-18) the shine tables: every row of the 4 quarters (kind 0's is never read), then the 3 strengths
        for (i = 0; i < 2048; i = i + 1) begin
            shine_table_write = 2'b01;  shine_table_row = i;
            // (half the rows a smooth rise, as a real table; half random)
            shine_table_word = (i[9]) ? $urandom : {i[8:1] + 8'd1 > 8'd255 ? 8'd255 : i[8:1] + 8'd1, i[8:1]};
            @(posedge clk); #1;
        end
        for (i = 1; i < 4; i = i + 1) begin
            shine_table_write = 2'b10;  shine_table_row = {i[1:0], 9'd0};  shine_table_word = (i == 2) ? 16'd255 : $urandom;
            @(posedge clk); #1;
        end
        shine_table_write = 0;
        new_matrix;
        new_lights;
        for (i = 0; i < N; i = i + 1) begin
            if (i % 40 == 39) new_matrix;
            if (i % 250 == 249) new_lights;
            if (i == N / 2) begin                                                  //(another view for the second half)
                tri_valid = 0;
                while (a[499]) begin @(posedge clk); #1; end                       //(the line empty first: the settings change between frames)
                focal = 16'd1024; near = 32'h0000_4000; side_k = 21'd86783;
            end
            for (k = 0; k < 3; k = k + 1) begin
                corners[k * 96 +: 32] = q16_random(-2, 2);
                corners[k * 96 + 32 +: 32] = q16_random(-2, 2);
                corners[k * 96 + 64 +: 32] = q16_random(-2, 2);
            end
            if ($urandom % 16 == 0) corners[$urandom % 3 * 96 + 64 +: 32] = q16_random(-300, 300);   //far or behind
            colour_in = {$urandom, $urandom, $urandom};
            switches_in = $urandom;
            normals_in = {$urandom, $urandom, $urandom};
            lit_in = $urandom;  shine_in = $urandom;  fogged_in = $urandom;  textured_in = $urandom;  texture_slot_in = $urandom;
            reflect_in = $urandom;
            uvs_in = {$urandom, $urandom, $urandom, $urandom, $urandom, $urandom};
            tri_valid = 1;
            @(posedge clk);
            while (!a[1]) @(posedge clk);
            #1;
            if ($urandom % 3 == 0) begin
                tri_valid = 0;
                repeat (1 + $urandom % 6) @(posedge clk);
                #1;
            end
        end
        tri_valid = 0;
        repeat (600) @(posedge clk);
        $display("Results: %0d clocks compared, %0d triangles out (%0d with corner 0 on the screen), %0d cut or gone at near, %0d cut at a side only, %0d lost, %0d clocks the line stopped",
                 clocks, triangles_out, on_screen, a[500 +: 32], a[532 +: 32], a[564 +: 32], stalls);
        $display("  clocks where an output is different: %0d", different_clocks);
        //(clipping, 2026-11-18: at least N / 40 triangles went through the clipper)
        if (different_clocks == 0 && triangles_out > N / 4 && on_screen > N / 20 && stalls > 100 && !a[499] && a[500 +: 32] > N / 40)
            $display("PASSED: every check is right");
        else
            $display("FAILED");
        $finish;
    end

endmodule
