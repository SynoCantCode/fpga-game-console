// raster_equal_tb.v (2026-11-17)
// IS GOWIN'S NETLIST OF THE RASTER THE SAME CIRCUIT AS THE VERILOG? The plain Verilog raster and Gowin's netlist of it
// (its modules renamed with "_net" at the end by tools/part_netlist_check.py; fog, texture_coords, the reciprocal and
// the delay lines are inside it) stand side by side, get exactly the same inputs, and EVERY output is compared on
// EVERY clock: the depth and colour writes (quads, masks, all 8 slots' numbers), the read quad, busy, tri_ready and
// the texture path's outputs (mask, quad, colour, textured, slot, level, the 4 pixels' u and v).
// Why: the raster was changed a lot on 2026-11-17 (one colour per quad, SCALE through one shifter, the pick choices
// as registers, delay_lut lines, pause, fog with 1 pixel) and its netlist had only drawn the flat cube.
// The stimulus: random triangles in a 64 x 32 tile made as raster_tb.v makes them (corners in 1/16 pixel -> edges,
// box, slots), among them thin slivers and ones bigger than the tile; flat and SMOOTH (random colour planes), FOGGED
// with a fog table of random words and changing fog colours, TEXTURED (random u, v planes, shifts, "steep"), every
// mix of the depth / colour switches, back to back and with gaps, and PAUSE at random in moods (as raster_tb's
// PAUSES). The depths read back come from a small memory the VERILOG raster's writes go into (a read takes one
// clock, as tile_bank), so both rasters see the same depths.
// (2026-11-21, the raster speed-ups) the reaches are worked out as card prep does; the switches (speed_a, speed_b)
// change at random every 200 triangles (all four settings), with a tile swap (the depths wiped) each time.
// It runs only through tools/part_netlist_check.py (Verilator, two-state: every register starts at 0 in both).
`timescale 1ns / 1ps

module raster_equal_tb;

    localparam SLOTS = 8, SPP = 2;
    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;

    reg tri_valid = 0, pause = 0;
    reg [4:0] box_qx0 = 0, box_qx1 = 0, box_qy0 = 0, box_qy1 = 0;
    reg signed [39:0] e0 = 0, e1 = 0, e2 = 0, a0 = 0, a1 = 0, a2 = 0, b0 = 0, b1 = 0, b2 = 0;
    reg [31:0] z = 0;  reg signed [31:0] za = 0, zb = 0;
    reg [31:0] colour = 0;
    reg smooth = 0, fogged = 0;
    reg [23:0] fog_colour = 0;
    reg fog_table_write = 0;  reg [7:0] fog_table_row = 0;  reg [15:0] fog_table_word = 0;
    reg [127:0] colour_p = 0, colour_pa = 0, colour_pb = 0;
    reg depth_test = 1, depth_write = 1, colour_write = 1;
    reg [3*SLOTS*28-1:0] slot_edge = 0;
    reg [SLOTS*32-1:0] slot_depth = 0;
    reg textured = 0;  reg [7:0] texture_slot = 0;  reg [4:0] texture_shift = 0;  reg texture_steep = 0;
    reg [26:0] tex_u = 0, tex_v = 0;
    reg signed [26:0] tex_ua = 0, tex_ub = 0, tex_va = 0, tex_vb = 0;
    reg [SLOTS*32-1:0] draw_read_depth = 0;
    reg signed [39:0] g0 = 0, g1 = 0, g2 = 0;     //(2026-11-21) the speed-ups' numbers (see "prepare")
    reg [31:0] z_reach = 0;
    reg z_safe = 0, speed_a = 1, speed_b = 1, swap = 0;

    // every output of one raster in one row of bits (the bits' places are in RASTER_PORTS below)
    localparam OUTS = 833;                    // (2026-11-19: + tex_blend's 2 bits)
    wire [OUTS-1:0] a, b;                     // a = the Verilog, b = Gowin's netlist
    integer i;                                // the triangle being sent (declared here: the report below names it)

`define RASTER_PORTS(o) ( \
        .clk(clk), .reset(reset), .tri_valid(tri_valid), .tri_ready(o[0]), .pause(pause), \
        .box_qx0(box_qx0), .box_qx1(box_qx1), .box_qy0(box_qy0), .box_qy1(box_qy1), \
        .e0(e0), .e1(e1), .e2(e2), .a0(a0), .a1(a1), .a2(a2), .b0(b0), .b1(b1), .b2(b2), \
        .z(z), .za(za), .zb(zb), .colour(colour), .smooth(smooth), .fogged(fogged), .fog_colour(fog_colour), \
        .fog_table_write(fog_table_write), .fog_table_row(fog_table_row), .fog_table_word(fog_table_word), \
        .colour_p(colour_p), .colour_pa(colour_pa), .colour_pb(colour_pb), \
        .depth_test(depth_test), .depth_write(depth_write), .colour_write(colour_write), .blend(colour[9:8]), .tex_blend(o[831 +: 2]), \
        .slot_edge(slot_edge), .slot_depth(slot_depth), \
        .textured(textured), .texture_slot(texture_slot), .texture_shift(texture_shift), .texture_steep(texture_steep), \
        .tex_u(tex_u), .tex_v(tex_v), .tex_ua(tex_ua), .tex_ub(tex_ub), .tex_va(tex_va), .tex_vb(tex_vb),         .g0(g0), .g1(g1), .g2(g2), .z_reach(z_reach), .z_safe(z_safe), .tex_lane({lane_of(tex_va, tex_vb), lane_of(tex_ua, tex_ub)}), .first_bits({({1'b0, box_qx0} + 6'd3 < {1'b0, box_qx1}), (box_qx0[1:0] == 2'd0), (a2 > 0), (a1 > 0), (a0 > 0)}), .speed_a(speed_a), .speed_b(speed_b), .swap(swap), \
        .busy(o[1]), .tex_drawn(o[2 +: 8]), .tex_quad(o[10 +: 10]), .tex_colour(o[20 +: 32]), .tex_fog(o[799 +: 32]), .tex_textured(o[52]), \
        .tex_slot(o[53 +: 8]), .tex_level(o[61 +: 4]), .tex_pu(o[65 +: 88]), .tex_pv(o[153 +: 88]), \
        .draw_read_quad(o[241 +: 10]), .draw_read_depth(draw_read_depth), .draw_write_quad(o[251 +: 10]), \
        .colour_write_quad(o[261 +: 10]), .colour_write_enable(o[271 +: 8]), .depth_write_enable(o[279 +: 8]), \
        .draw_write_colour(o[287 +: 256]), .draw_write_depth(o[543 +: 256]))

    // (2026-11-21) the texture lane's numbers, as card prep makes them: {-q, q, A + B}, q = (A + B) / 4 rounded down
    function [80:0] lane_of(input [26:0] ta, input [26:0] tb);
        reg signed [27:0] both;
        reg [26:0] q;
        begin
            both = $signed(ta) + $signed(tb);
            q = {both[27], both[27:2]};
            lane_of = {-q, q, both[26:0]};
        end
    endfunction
    raster verilog `RASTER_PORTS(a);
    raster_net netlist `RASTER_PORTS(b);

    function [8*20-1:0] name_of(input integer bit_at);
        name_of = (bit_at == 0) ? "tri_ready" : (bit_at == 1) ? "busy" : (bit_at < 10) ? "tex_drawn" : (bit_at < 20) ? "tex_quad" :
                  (bit_at < 52) ? "tex_colour" : (bit_at == 52) ? "tex_textured" : (bit_at < 61) ? "tex_slot" :
                  (bit_at < 65) ? "tex_level" : (bit_at < 153) ? "tex_pu" : (bit_at < 241) ? "tex_pv" :
                  (bit_at < 251) ? "draw_read_quad" : (bit_at < 261) ? "draw_write_quad" : (bit_at < 271) ? "colour_write_quad" :
                  (bit_at < 279) ? "colour_write_enable" : (bit_at < 287) ? "depth_write_enable" :
                  (bit_at < 543) ? "draw_write_colour" : (bit_at < 799) ? "draw_write_depth" : (bit_at < 831) ? "tex_fog" : "tex_blend";
    endfunction

    // ---- the depths: a small memory the Verilog raster's writes go into; a read takes one clock ----
    reg [SLOTS*32-1:0] depths [0:1023];
    integer n, first_bit;
    initial for (n = 0; n < 1024; n = n + 1) depths[n] = 0;

    // ---- pause: at random, in moods (rarely, half the time, long stops, mostly), and stretches without any ----
    integer pause_mood = 0, pause_clock = 0, paused_clocks = 0;
    integer clocks = 0, different_clocks = 0;
    integer colour_writes = 0, depth_writes = 0, tex_quads = 0, tex_textured_quads = 0;
    always @(posedge clk) begin
        pause_clock = pause_clock + 1;
        if (pause_clock % 400 == 0) pause_mood = $urandom % 6;
        case (pause_mood)
            0: pause <= (($urandom & 15) == 0);
            1: pause <= $urandom;
            2: pause <= ((pause_clock % 64) < 40);
            3: pause <= (($urandom & 3) != 0);
            default: pause <= 0;
        endcase
        if (pause) paused_clocks = paused_clocks + 1;

        draw_read_depth <= depths[a[241 +: 10]];
        for (n = 0; n < SLOTS; n = n + 1)
            if (a[279 + n]) depths[a[251 +: 10]][n * 32 +: 32] <= a[543 + n * 32 +: 32];

        if (!reset) begin
            clocks = clocks + 1;
            if (a !== b) begin
                different_clocks = different_clocks + 1;
                if (different_clocks <= 8) begin
                    first_bit = 0;
                    for (n = OUTS - 1; n >= 0; n = n - 1) if (a[n] !== b[n]) first_bit = n;
                    $display("  different at %0t (triangle %0d: smooth %b fogged %b textured %b), first at bit %0d (%0s):",
                             $time, i, smooth, fogged, textured, first_bit, name_of(first_bit));
                    $display("     Verilog colour mask %b quad %0d colours %h | tex mask %b colour %h level %h pu %h",
                             a[271 +: 8], a[261 +: 10], a[287 +: 256], a[2 +: 8], a[20 +: 32], a[61 +: 4], a[65 +: 88]);
                    $display("     netlist colour mask %b quad %0d colours %h | tex mask %b colour %h level %h pu %h",
                             b[271 +: 8], b[261 +: 10], b[287 +: 256], b[2 +: 8], b[20 +: 32], b[61 +: 4], b[65 +: 88]);
                end
            end
            if (a[271 +: 8] != 0) colour_writes = colour_writes + 1;
            if (a[279 +: 8] != 0) depth_writes = depth_writes + 1;
            if (a[2 +: 8] != 0) begin tex_quads = tex_quads + 1;  tex_textured_quads = tex_textured_quads + a[52]; end
        end
    end

    // ---- "setup", done by the test as in raster_tb.v: corners (1/16 pixel, tile coordinates) -> the raster's inputs ----
    function integer edge_at(input integer xi, input integer yi, input integer xj, input integer yj,
                             input integer px, input integer py);
        edge_at = (xj - xi) * (py - yi) - (yj - yi) * (px - xi);
    endfunction
    function integer floor16(input integer v);
        floor16 = (v >= 0) ? v / 16 : -((-v + 15) / 16);
    endfunction
    function integer sample_d(input integer sm);        // the sample points: (-4, -4) and (4, 4) sixteenths
        sample_d = (sm == 0) ? -4 : 4;
    endfunction

    // (2026-11-21) THE REACHES, as card prep works them out (raster.v: THE GROUP JUMP AND COARSE DEPTH)
    function signed [39:0] reach_of(input signed [39:0] ea, input signed [39:0] eb);
        reg signed [39:0] p;
        begin
            p = ((ea >>> 4) + (eb >>> 4)) <<< 2;
            reach_of = ((ea > 0) ? 6 * ea : 40'sd0) + ((ea > 0) ? ea : 40'sd0) + ((eb > 0) ? eb : 40'sd0) + ((p < 0) ? -p : p);
        end
    endfunction
    reg signed [63:0] r_m, r_span, r_za, r_zb;

    integer vx [0:2];
    integer vy [0:2];
    reg usable;
    task prepare(input integer x0, input integer y0, input integer x1, input integer y1,
                 input integer x2, input integer y2);
        integer area, t, minx, maxx, miny, maxy, px, py, pix, smp, right, down;
        begin
            vx[0] = x0; vy[0] = y0; vx[1] = x1; vy[1] = y1; vx[2] = x2; vy[2] = y2;
            area = edge_at(vx[0], vy[0], vx[1], vy[1], vx[2], vy[2]);
            if (area < 0) begin
                t = vx[1]; vx[1] = vx[2]; vx[2] = t;
                t = vy[1]; vy[1] = vy[2]; vy[2] = t;
                area = -area;
            end
            minx = floor16(vx[0]); maxx = minx; miny = floor16(vy[0]); maxy = miny;
            for (t = 1; t < 3; t = t + 1) begin
                if (floor16(vx[t]) < minx) minx = floor16(vx[t]);
                if (floor16(vx[t]) > maxx) maxx = floor16(vx[t]);
                if (floor16(vy[t]) < miny) miny = floor16(vy[t]);
                if (floor16(vy[t]) > maxy) maxy = floor16(vy[t]);
            end
            if (minx < 0) minx = 0;  if (miny < 0) miny = 0;
            if (maxx > 63) maxx = 63;  if (maxy > 31) maxy = 31;
            usable = (area > 0) && (minx <= maxx) && (miny <= maxy);
            box_qx0 = minx / 2; box_qx1 = maxx / 2; box_qy0 = miny / 2; box_qy1 = maxy / 2;
            px = box_qx0 * 2 * 16 + 8;  py = box_qy0 * 2 * 16 + 8;
            e0 = edge_at(vx[1], vy[1], vx[2], vy[2], px, py);
            e1 = edge_at(vx[2], vy[2], vx[0], vy[0], px, py);
            e2 = edge_at(vx[0], vy[0], vx[1], vy[1], px, py);
            a0 = -(vy[2] - vy[1]) * 16;  b0 = (vx[2] - vx[1]) * 16;
            a1 = -(vy[0] - vy[2]) * 16;  b1 = (vx[0] - vx[2]) * 16;
            a2 = -(vy[1] - vy[0]) * 16;  b2 = (vx[1] - vx[0]) * 16;
            for (t = 0; t < SLOTS; t = t + 1) begin
                pix = t / SPP;  smp = t % SPP;  right = pix % 2;  down = pix / 2;
                slot_edge[(0 * SLOTS + t) * 28 +: 28] = right * a0 + down * b0 + (a0 * sample_d(smp) + b0 * sample_d(smp)) / 16;
                slot_edge[(1 * SLOTS + t) * 28 +: 28] = right * a1 + down * b1 + (a1 * sample_d(smp) + b1 * sample_d(smp)) / 16;
                slot_edge[(2 * SLOTS + t) * 28 +: 28] = right * a2 + down * b2 + (a2 * sample_d(smp) + b2 * sample_d(smp)) / 16;
                slot_depth[t * 32 +: 32] = right * za + down * zb + ((za * sample_d(smp) + zb * sample_d(smp) + 8) >>> 4);
            end
            g0 = e0 + reach_of(a0, b0);  g1 = e1 + reach_of(a1, b1);  g2 = e2 + reach_of(a2, b2);
            r_za = za;  r_zb = zb;
            r_m = ((r_za > 0) ? 23 * r_za : 0) + ((r_zb > 0) ? r_zb : 0)
                  + ((r_za + r_zb < 0) ? $signed(slot_depth[0 +: 32]) : $signed(slot_depth[32 +: 32]));
            z_reach = z + r_m[31:0];
            r_span = 128 * ((r_za < 0) ? -r_za : r_za) + 32 * ((r_zb < 0) ? -r_zb : r_zb) + 1;
            z_safe = ({32'd0, z} >= r_span) && ({32'd0, z} + r_span < 64'h1_0000_0000);
        end
    endtask

    function integer spot(input integer size);           // a corner's place: in the tile, now and then well outside it
        spot = ($urandom % 8 == 0) ? $signed($urandom % (size * 4)) - size * 2 + size / 2 : $urandom % size;
    endfunction

    localparam N = 1000;                     //(about 12 minutes on the netlist)
    integer k, sx, sy, kind, sent = 0, smooth_sent = 0, fogged_sent = 0, textured_sent = 0;
    initial begin
        $display("raster, Verilog against Gowin's netlist: %0d random triangles, every output on every clock", N);
        repeat (3) @(posedge clk);
        #1 reset = 0;
        for (i = 0; i < 256; i = i + 1) begin            // the fog table: random words
            fog_table_write = 1;  fog_table_row = i;  fog_table_word = $urandom;
            @(posedge clk); #1;
        end
        fog_table_write = 0;
        for (i = 0; i < N; i = i + 1) begin
            // (the settings of a frame change only while nothing is drawn)
            if (i % 200 == 199) begin
                tri_valid = 0;
                @(posedge clk);
                while (a[1]) @(posedge clk);
                repeat (30) @(posedge clk);
                #1 fog_colour = $urandom;
                for (k = 0; k < 16; k = k + 1) begin
                    fog_table_write = 1;  fog_table_row = $urandom;  fog_table_word = $urandom;
                    @(posedge clk); #1;
                end
                fog_table_write = 0;
                //(2026-11-21) the speed-ups' switches at random; a new tile (the depths wiped, the swap)
                {speed_b, speed_a} = $urandom;
                for (n = 0; n < 1024; n = n + 1) depths[n] = 0;
                swap = 1;  @(posedge clk); #1;  swap = 0;
            end
            if (i % 100 == 0) $display("  ... triangle %0d, %0d clocks, %0d different", i, clocks, different_clocks);
            usable = 0;
            while (!usable) begin
                kind = $urandom % 8;
                sx = spot(1024);  sy = spot(512);
                z = $urandom;  za = $signed($urandom % 4001) - 2000;  zb = $signed($urandom % 4001) - 2000;
                if ($urandom % 4 == 0) begin za = $urandom;  zb = $urandom; end
                if (kind == 0)        // a thin sliver
                    prepare(sx, sy, sx + $signed($urandom % 1200) - 600, sy + $signed($urandom % 600) - 300,
                            sx + $signed($urandom % 24) - 12, sy + $signed($urandom % 24) - 12);
                else if (kind < 4)    // a small one
                    prepare(sx, sy, sx + $signed($urandom % 160) - 80, sy + $signed($urandom % 160) - 80,
                            sx + $signed($urandom % 160) - 80, sy + $signed($urandom % 160) - 80);
                else
                    prepare(sx, sy, spot(1024), spot(512), spot(1024), spot(512));
            end
            colour = $urandom;
            smooth = $urandom;  fogged = $urandom;  textured = $urandom;
            for (k = 0; k < 4; k = k + 1) begin
                colour_p[k * 32 +: 32] = $urandom;
                colour_pa[k * 32 +: 32] = ($urandom % 2) ? $urandom : $signed($urandom) >>> (8 + $urandom % 16);
                colour_pb[k * 32 +: 32] = ($urandom % 2) ? $urandom : $signed($urandom) >>> (8 + $urandom % 16);
            end
            {depth_test, depth_write, colour_write} = ($urandom % 3 == 0) ? $urandom : 3'b111;
            texture_slot = $urandom;  texture_shift = $urandom;  texture_steep = ($urandom % 8 == 0);
            tex_u = $urandom;  tex_v = $urandom;
            tex_ua = $signed($urandom) >>> (5 + $urandom % 20);  tex_ub = $signed($urandom) >>> (5 + $urandom % 20);
            tex_va = $signed($urandom) >>> (5 + $urandom % 20);  tex_vb = $signed($urandom) >>> (5 + $urandom % 20);
            sent = sent + 1;  smooth_sent = smooth_sent + smooth;  fogged_sent = fogged_sent + fogged;
            textured_sent = textured_sent + textured;
            tri_valid = 1;
            @(posedge clk);
            while (!a[0]) @(posedge clk);
            #1;
            if ($urandom % 3 == 0) begin
                tri_valid = 0;
                repeat (1 + $urandom % 30) @(posedge clk);
                #1;
            end
        end
        tri_valid = 0;
        @(posedge clk);
        while (a[1]) @(posedge clk);
        repeat (100) @(posedge clk);
        $display("Results: %0d clocks compared (%0d paused); %0d triangles: %0d smooth, %0d fogged, %0d textured",
                 clocks, paused_clocks, sent, smooth_sent, fogged_sent, textured_sent);
        $display("  clocks with a colour write %0d, a depth write %0d, a quad to the texture path %0d (%0d textured)",
                 colour_writes, depth_writes, tex_quads, tex_textured_quads);
        $display("  clocks where an output is different: %0d", different_clocks);
        if (different_clocks == 0 && colour_writes > 3000 && depth_writes > 3000 && tex_textured_quads > 1000 &&
            paused_clocks > 1000 && smooth_sent > N / 4 && fogged_sent > N / 4)
            $display("PASSED: every check is right");
        else
            $display("FAILED");
        $finish;
    end

endmodule
