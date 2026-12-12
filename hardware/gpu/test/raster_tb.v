// raster_tb.v
// Test for raster.v with the real tile_memory. The test plays "setup": it makes triangles from 3 corners (positions
// in 1/16-pixel steps, some reaching outside the tile), works out their edge values, box and depth plane, and hands
// them to the raster. 2x ANTI-ALIASING (2026-11-12; was 4x): the test also works out each of the SLOTS = 8 slots' offsets (slot =
// pixel x SPP + sample, SPP = 2), as card_prep does. A model (a plain software rasterizer, one SAMPLE POINT at a time, straight from the
// corners) says what every sample of the tile should be. Checks:
//   1. one big triangle: exactly the right pixels coloured, and nothing outside it
//   2. depth: three overlapping triangles sent far / near / middle: the nearest one wins everywhere
//   3. forwarding: hundreds of tiny triangles sent back to back on the same few quads (the hazard case)
//   4. the switches: depth write off (see-through things), colour write off, depth test off
//   5. 600 random triangles with random switches, sometimes back to back, sometimes with gaps
//   6. speed: back to back, one quad per clock with no gap between triangles
// (2026-11-21, the raster speed-ups) SPEED sets the raster's switches (bit 0 = A, the group jump; bit 1 = B, coarse
// depth; run_tests.sh runs 3 = both on and 0 = both off). The pictures must be the model's in every setting; the speed
// test asks for exactly one quad a clock with both off, and for no more clocks than quads with any on. The bench works
// out the reaches the raster needs as card prep does (set_reaches).
// Run it with run_tests.sh in this folder.
`timescale 1ns / 1ps

module raster_tb;
    parameter SPEED = 3;

    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;

    // ---- tile_memory ----
    reg swap = 0;
    reg [31:0] clear_colour = 32'hFF20_3040;
    reg [9:0] out_quad = 0;  reg out_take = 0;
    localparam SLOTS = 8, SPP = 2;                                       // 2x anti-aliasing: 4 pixels x 2 samples
    wire [SLOTS*32-1:0] out_colour, draw_read_colour, draw_read_depth;   // SLOTS slots of 32 bits
    wire [9:0] raster_read_quad, draw_write_quad, colour_write_quad;
    wire [SLOTS-1:0] colour_write_enable, depth_write_enable;
    wire [SLOTS*32-1:0] draw_write_colour, draw_write_depth;

    // the test borrows the read port to look at the tile while the raster is idle
    reg checking = 0;  reg [9:0] check_quad = 0;
    wire [9:0] draw_read_quad = checking ? check_quad : raster_read_quad;

    tile_memory tiles (
        .clk(clk), .reset(reset), .swap(swap), .clear_colour(clear_colour),
        .draw_read_quad(draw_read_quad), .colour_read_quad(draw_read_quad), .draw_read_colour(draw_read_colour), .draw_read_depth(draw_read_depth),
        .draw_write_quad(draw_write_quad), .colour_write_quad(colour_write_quad), .colour_write_enable(colour_write_enable),
        .depth_write_enable(depth_write_enable), .draw_write_colour(draw_write_colour),
        .draw_write_depth(draw_write_depth),
        .out_quad(out_quad), .out_take(out_take), .out_colour(out_colour));

    // ---- the raster ----
    // PAUSE (2026-11-17): with -DPAUSES the walker is paused at random, in moods (rarely, half the time, long stops).
    // What is drawn must be the same as without: a pause only moves quads later.
    reg pause = 0;
    `ifdef PAUSES
    integer pause_mood = 0, pause_clock = 0, paused_clocks = 0;
    //(changed right after the rising edge, like every input the bench drives: steady for the whole clock)
    always @(posedge clk) begin
        pause_clock = pause_clock + 1;
        if (pause_clock % 400 == 0) pause_mood = $random & 3;
        case (pause_mood)
            0: pause <= (($random & 15) == 0);
            1: pause <= $random;
            2: pause <= ((pause_clock % 64) < 40);
            default: pause <= (($random & 3) != 0);
        endcase
        if (pause) paused_clocks = paused_clocks + 1;
    end
    `endif
    wire [SLOTS-1:0] tex_drawn;
    wire [31:0] tex_colour;
    reg tri_valid = 0;
    wire tri_ready, busy;
    reg [4:0] box_qx0 = 0, box_qx1 = 0, box_qy0 = 0, box_qy1 = 0;
    reg signed [39:0] e0 = 0, e1 = 0, e2 = 0, a0 = 0, a1 = 0, a2 = 0, b0 = 0, b1 = 0, b2 = 0;
    reg [31:0] z = 0;  reg signed [31:0] za = 0, zb = 0;
    reg [31:0] colour = 0;
    reg smooth = 0;                              // SMOOTH SHADING: the colour planes (P = colour x q / 512 per channel)
    reg [127:0] colour_p = 0, colour_pa = 0, colour_pb = 0;
    reg depth_test = 1, depth_write = 1, colour_write = 1;
    reg [3*SLOTS*28-1:0] slot_edge = 0;          // each slot's edge offsets (edge k, slot t at (k x SLOTS + t) x 28)
    reg [SLOTS*32-1:0] slot_depth = 0;           // each slot's depth offset
    // (2026-11-21) the speed-ups' numbers, as card prep works them out (see set_reaches)
    reg signed [39:0] g0 = 0, g1 = 0, g2 = 0;
    reg [31:0] z_reach = 0;
    reg z_safe = 0;

    raster raster (
        .fogged(1'b0), .fog_colour(24'd0), .fog_table_write(1'b0), .fog_table_row(8'd0), .fog_table_word(16'd0),
        .clk(clk), .reset(reset),
        .tri_valid(tri_valid), .tri_ready(tri_ready), .pause(pause),
        .box_qx0(box_qx0), .box_qx1(box_qx1), .box_qy0(box_qy0), .box_qy1(box_qy1),
        .e0(e0), .e1(e1), .e2(e2), .a0(a0), .a1(a1), .a2(a2), .b0(b0), .b1(b1), .b2(b2),
        .z(z), .za(za), .zb(zb), .colour(colour),
        .depth_test(depth_test), .depth_write(depth_write), .colour_write(colour_write), .blend(2'd0), .tex_blend(),
        .slot_edge(slot_edge), .slot_depth(slot_depth),
        .textured(1'b0), .texture_slot(8'd0), .texture_shift(5'd0), .texture_steep(1'b0), .tex_u(27'd0), .tex_v(27'd0),
        .tex_ua(27'sd0), .tex_ub(27'sd0), .tex_va(27'sd0), .tex_vb(27'sd0),
        .g0(g0), .g1(g1), .g2(g2), .z_reach(z_reach), .z_safe(z_safe), .tex_lane(162'd0), .first_bits({({1'b0, box_qx0} + 6'd3 < {1'b0, box_qx1}), (box_qx0[1:0] == 2'd0), (a2 > 0), (a1 > 0), (a0 > 0)}),
        .speed_a(SPEED % 2 == 1), .speed_b(SPEED / 2 == 1), .swap(swap),
        .tex_drawn(tex_drawn), .tex_quad(), .tex_colour(tex_colour), .tex_textured(), .tex_slot(), .tex_level(), .tex_pu(), .tex_pv(),
        .smooth(smooth), .colour_p(colour_p), .colour_pa(colour_pa), .colour_pb(colour_pb),
        .busy(busy),
        .draw_read_quad(raster_read_quad), .draw_read_depth(draw_read_depth),
        .draw_write_quad(draw_write_quad), .colour_write_quad(colour_write_quad), .colour_write_enable(colour_write_enable),
        .depth_write_enable(depth_write_enable), .draw_write_colour(draw_write_colour),
        .draw_write_depth(draw_write_depth));

    // ---- the model: the tile's samples, [(y * 64 + x) * SPP + sample] ----
    reg [31:0] model_colour [0:64*64*SPP-1];
    reg [31:0] model_depth  [0:64*64*SPP-1];

    // the SPP sample points, in 1/16 pixel from the pixel's centre (the same as card_prep's: (-4, -4), (4, 4))
    function integer sample_dx(input integer sm);
        sample_dx = (sm == 0) ? -4 : 4;
    endfunction
    function integer sample_dy(input integer sm);
        sample_dy = (sm == 0) ? -4 : 4;
    endfunction
    // a sample's depth change from its pixel's centre: (za dx + zb dy) / 16, rounded (as card_prep does it)
    function integer sample_dz(input integer sm);
        sample_dz = (za * sample_dx(sm) + zb * sample_dy(sm) + 8) >>> 4;
    endfunction

    integer failures = 0, wrong = 0;

    // ---- the texture outputs' mask and colours = the colour write's, 6 ticks later (2026-11-17) ----
    reg [6*SLOTS-1:0] mask_was = 0;
    reg [6*128-1:0] colours_was = 0;
    integer late_wrong = 0, late_checked = 0, px;
    reg [127:0] pixels_now;
    always @(posedge clk) begin
        if (!reset) begin
            if (tex_drawn !== mask_was[5*SLOTS +: SLOTS]) late_wrong = late_wrong + 1;
            else if (tex_drawn != 0) begin
                late_checked = late_checked + 1;
                if ({4{tex_colour}} !== colours_was[5*128 +: 128]) late_wrong = late_wrong + 1;
            end
        end
        for (px = 0; px < 4; px = px + 1) pixels_now[px * 32 +: 32] = draw_write_colour[px * SPP * 32 +: 32];
        mask_was <= reset ? {6*SLOTS{1'b0}} : {mask_was[5*SLOTS-1:0], colour_write_enable};
        colours_was <= {colours_was[5*128-1:0], pixels_now};
    end

    task check(input [8*60-1:0] what, input integer got_value, input integer expected);
        if (got_value == expected) $display("  ok    %0s: %0d", what, got_value);
        else begin $display("  FAIL  %0s: got %0d, expected %0d", what, got_value, expected); failures = failures + 1; end
    endtask

    task tick;
        begin @(posedge clk); #1; end
    endtask

    // ---- "setup", done by the test: corners (in 1/16 pixel, tile coordinates) -> the raster's inputs ----
    // the edge from corner i to corner j, at point (px, py): (xj - xi)(py - yi) - (yj - yi)(px - xi)
    function integer edge_at(input integer xi, input integer yi, input integer xj, input integer yj,
                             input integer px, input integer py);
        edge_at = (xj - xi) * (py - yi) - (yj - yi) * (px - xi);
    endfunction

    function integer floor16(input integer v);          // v / 16, rounded down (also for negative v)
        floor16 = (v >= 0) ? v / 16 : -((-v + 15) / 16);
    endfunction

    integer vx [0:2];
    integer vy [0:2];
    reg usable;                                          // 0 = the triangle is flat or misses the tile

    // pick a triangle's switches and plane, then work out its edges and box. Sets "usable"
    task prepare(input integer x0, input integer y0, input integer x1, input integer y1,
                 input integer x2, input integer y2);
        integer area, t, minx, maxx, miny, maxy, px, py;
        begin
            vx[0] = x0; vy[0] = y0; vx[1] = x1; vy[1] = y1; vx[2] = x2; vy[2] = y2;
            area = edge_at(vx[0], vy[0], vx[1], vy[1], vx[2], vy[2]);
            if (area < 0) begin                          // make it go the "inside is positive" way round
                t = vx[1]; vx[1] = vx[2]; vx[2] = t;
                t = vy[1]; vy[1] = vy[2]; vy[2] = t;
                area = -area;
            end
            // the box: pixels whose centres could be inside, cut to the tile, in quads
            minx = floor16(vx[0]); maxx = minx; miny = floor16(vy[0]); maxy = miny;
            for (t = 1; t < 3; t = t + 1) begin
                if (floor16(vx[t]) < minx) minx = floor16(vx[t]);
                if (floor16(vx[t]) > maxx) maxx = floor16(vx[t]);
                if (floor16(vy[t]) < miny) miny = floor16(vy[t]);
                if (floor16(vy[t]) > maxy) maxy = floor16(vy[t]);
            end
            if (minx < 0) minx = 0;  if (miny < 0) miny = 0;
            if (maxx > 63) maxx = 63;  if (maxy > 31) maxy = 31;     // the tile: 64 x 32
            usable = (area > 0) && (minx <= maxx) && (miny <= maxy);
            box_qx0 = minx / 2; box_qx1 = maxx / 2; box_qy0 = miny / 2; box_qy1 = maxy / 2;
            // edge values at the centre of the box's first pixel, and their steps per pixel (16 sixteenths)
            px = box_qx0 * 2 * 16 + 8;  py = box_qy0 * 2 * 16 + 8;
            e0 = edge_at(vx[1], vy[1], vx[2], vy[2], px, py);
            e1 = edge_at(vx[2], vy[2], vx[0], vy[0], px, py);
            e2 = edge_at(vx[0], vy[0], vx[1], vy[1], px, py);
            a0 = -(vy[2] - vy[1]) * 16;  b0 = (vx[2] - vx[1]) * 16;
            a1 = -(vy[0] - vy[2]) * 16;  b1 = (vx[0] - vx[2]) * 16;
            a2 = -(vy[1] - vy[0]) * 16;  b2 = (vx[1] - vx[0]) * 16;
            set_slots;
        end
    endtask

    // the slots' offsets from the quad's top-left pixel centre: pixel (0, a, b or a + b) + sample (a dx + b dy) / 16
    task set_slots;
        integer t, pix, smp, right, down;
        begin
            for (t = 0; t < SLOTS; t = t + 1) begin
                pix = t / SPP;  smp = t % SPP;  right = pix % 2;  down = pix / 2;
                slot_edge[(0 * SLOTS + t) * 28 +: 28] = right * a0 + down * b0 + (a0 * sample_dx(smp) + b0 * sample_dy(smp)) / 16;
                slot_edge[(1 * SLOTS + t) * 28 +: 28] = right * a1 + down * b1 + (a1 * sample_dx(smp) + b1 * sample_dy(smp)) / 16;
                slot_edge[(2 * SLOTS + t) * 28 +: 28] = right * a2 + down * b2 + (a2 * sample_dx(smp) + b2 * sample_dy(smp)) / 16;
                slot_depth[t * 32 +: 32] = right * za + down * zb + sample_dz(smp);
            end
        end
    endtask

    // the model draws the prepared triangle, one sample point at a time, with the plain formula
    task model_draw;
        integer x, y, sm, dx, dy, k0, k1, k2, px, py, at;
        reg [31:0] pz;
        begin
            for (y = box_qy0 * 2; y <= box_qy1 * 2 + 1; y = y + 1)
                for (x = box_qx0 * 2; x <= box_qx1 * 2 + 1; x = x + 1)
                    for (sm = 0; sm < SPP; sm = sm + 1) begin
                        px = x * 16 + 8 + sample_dx(sm);  py = y * 16 + 8 + sample_dy(sm);
                        k0 = edge_at(vx[1], vy[1], vx[2], vy[2], px, py);
                        k1 = edge_at(vx[2], vy[2], vx[0], vy[0], px, py);
                        k2 = edge_at(vx[0], vy[0], vx[1], vy[1], px, py);
                        dx = x - box_qx0 * 2;  dy = y - box_qy0 * 2;
                        pz = z + za * dx + zb * dy + sample_dz(sm);
                        at = (y * 64 + x) * SPP + sm;
                        if (k0 >= 0 && k1 >= 0 && k2 >= 0 && (!depth_test || pz > model_depth[at])) begin
                            if (colour_write) model_colour[at] = smooth ? smooth_colour(x, y) : colour;
                            if (depth_write)  model_depth[at] = pz;
                        end
                    end
        end
    endtask

    // (2026-11-21) THE REACHES, as card prep works them out (raster.v: THE GROUP JUMP AND COARSE DEPTH)
    function signed [39:0] reach_of(input signed [39:0] ea, input signed [39:0] eb);
        reg signed [39:0] p;
        begin
            p = ((ea >>> 4) + (eb >>> 4)) <<< 2;
            reach_of = ((ea > 0) ? 6 * ea : 40'sd0) + ((ea > 0) ? ea : 40'sd0) + ((eb > 0) ? eb : 40'sd0) + ((p < 0) ? -p : p);
        end
    endfunction
    reg signed [63:0] r_m, r_span, r_za, r_zb;
    task set_reaches;
        begin
            g0 = e0 + reach_of(a0, b0);  g1 = e1 + reach_of(a1, b1);  g2 = e2 + reach_of(a2, b2);
            r_za = za;  r_zb = zb;
            r_m = ((r_za > 0) ? 23 * r_za : 0) + ((r_zb > 0) ? r_zb : 0)
                  + ((r_za + r_zb < 0) ? $signed(slot_depth[0 +: 32]) : $signed(slot_depth[32 +: 32]));
            z_reach = z + r_m[31:0];
            r_span = 128 * ((r_za < 0) ? -r_za : r_za) + 32 * ((r_zb < 0) ? -r_zb : r_zb) + 1;
            z_safe = ({32'd0, z} >= r_span) && ({32'd0, z} + r_span < 64'h1_0000_0000);
        end
    endtask

    // hand the prepared triangle to the raster (keeps tri_valid up if "back_to_back", like a busy setup stage)
    integer quads_sent = 0;
    task send(input back_to_back);
        begin
            set_reaches;
            tri_valid = 1;
            while (!tri_ready) tick;
            tick;                                        // this tick takes it
            if (!back_to_back) tri_valid = 0;
            model_draw;
            quads_sent = quads_sent + (box_qx1 - box_qx0 + 1) * (box_qy1 - box_qy0 + 1);
        end
    endtask

    // (2026-11-12, the colour lane: once the raster says "not busy", NO write may come any more, or a tile could be
    // swapped before its last colours land: the 20 ticks after are watched)
    integer late_writes = 0, w_watch;
    task finish_drawing;
        begin
            tri_valid = 0; while (busy) tick;
            for (w_watch = 0; w_watch < 20; w_watch = w_watch + 1) begin
                if (colour_write_enable != 0 || depth_write_enable != 0 || tex_drawn != 0) late_writes = late_writes + 1;
                tick;
            end
        end
    endtask

    // is sample point sm of pixel (x, y) inside the triangle? (the same sum the model's drawing does)
    function inside_at(input integer x, input integer y, input integer sm);
        integer px, py;
        begin
            px = x * 16 + 8 + sample_dx(sm);  py = y * 16 + 8 + sample_dy(sm);
            inside_at = edge_at(vx[1], vy[1], vx[2], vy[2], px, py) >= 0 && edge_at(vx[2], vy[2], vx[0], vy[0], px, py) >= 0
                        && edge_at(vx[0], vy[0], vx[1], vy[1], px, py) >= 0;
        end
    endfunction
    // the model's colour for pixel (x, y) of a smooth triangle: each channel's P x 512 / q, both taken WHERE THE
    // TRIANGLE IS (2026-11-16: a centre outside the triangle gave white pixels on edge-on faces):
    //   q: the quad's centre if pixel 0's sample 1 and pixel 3's sample 0 are inside (the centre is half way between
    //      them); otherwise at the quad's first inside sample point (slot = pixel x 2 + sample)
    //   P: the pixel's centre if both its samples are inside; only sample 0: a quarter pixel up-left
    //      (- (A + B) / 4); only sample 1: a quarter down-right
    function [31:0] smooth_colour(input integer x, input integer y);
        integer h, qdx, qdy, dx, dy, half_za, half_zb, t, pick, tx, ty, centre;
        reg [31:0] qc, pv, quarter, half;
        reg signed [32:0] both;
        reg signed [63:0] v;
        begin
            dx = x - box_qx0 * 2;  dy = y - box_qy0 * 2;                        // from the box's first pixel
            qdx = (x / 2) * 2 - box_qx0 * 2;  qdy = (y / 2) * 2 - box_qy0 * 2;  // its quad's top-left pixel
            tx = (x / 2) * 2;  ty = (y / 2) * 2;
            // half a pixel's depth step, worked out ON ITS OWN (signed): inside a sum with the unsigned z, ">>>" would
            // shift a negative step as if it were a huge positive number (the signed / unsigned trap: the hardware's
            // half_za / half_zb are separate signed wires for the same reason; this model had the trap, 2026-11-12)
            half_za = za >>> 1;  half_zb = zb >>> 1;
            // 2026-11-17: ONE COLOUR PER QUAD: P is taken where q is (the quad's centre, or its first inside sample)
            centre = (inside_at(tx, ty, 1) && inside_at(tx + 1, ty + 1, 0)) ? 1 : 0;
            pick = 0;
            for (t = SLOTS - 1; t >= 0; t = t - 1)
                if (inside_at(tx + (t / SPP) % 2, ty + (t / SPP) / 2, t % SPP)) pick = t;
            if (centre != 0)
                qc = z + za * qdx + zb * qdy + half_za + half_zb;
            else begin
                pick = 0;
                for (t = SLOTS - 1; t >= 0; t = t - 1)
                    if (inside_at(tx + (t / SPP) % 2, ty + (t / SPP) / 2, t % SPP)) pick = t;
                qc = z + za * (qdx + (pick / SPP) % 2) + zb * (qdy + (pick / SPP) / 2) + sample_dz(pick % SPP);
            end
            for (h = 0; h < 4; h = h + 1) begin
                both = $signed(colour_pa[h * 32 +: 32]) + $signed(colour_pb[h * 32 +: 32]);
                quarter = both >>> 2;
                half = both >>> 1;
                if (centre != 0)
                    pv = colour_p[h * 32 +: 32] + $signed(colour_pa[h * 32 +: 32]) * qdx + $signed(colour_pb[h * 32 +: 32]) * qdy + half;
                else begin
                    pv = colour_p[h * 32 +: 32] + $signed(colour_pa[h * 32 +: 32]) * (qdx + (pick / SPP) % 2)
                                                + $signed(colour_pb[h * 32 +: 32]) * (qdy + (pick / SPP) / 2);
                    pv = (pick % SPP == 0) ? pv - quarter : pv + quarter;
                end
                v = ($signed({{32{pv[31]}}, pv}) * 512 + $signed({33'd0, qc[31:1]})) / $signed({32'd0, qc});
                smooth_colour[h * 8 +: 8] = (v < 0) ? 8'd0 : (v > 255) ? 8'd255 : v[7:0];
            end
        end
    endfunction
    reg smooth_check = 0;
    function within_1(input [31:0] got, input [31:0] want);
        integer h, d;
        begin
            within_1 = 1;
            for (h = 0; h < 4; h = h + 1) begin
                d = got[h * 8 +: 8] - want[h * 8 +: 8];
                if (d > 1 || d < -1) within_1 = 0;
            end
        end
    endfunction

    // look at the whole tile and count samples that differ from the model
    task compare_tile;
        integer q, t, x, y, at;
        begin
            checking = 1;
            for (q = 0; q < 512; q = q + 1) begin
                check_quad = q; tick;
                for (t = 0; t < SLOTS; t = t + 1) begin
                    x = (q % 32) * 2 + (t / SPP) % 2;  y = (q / 32) * 2 + (t / SPP) / 2;
                    at = (y * 64 + x) * SPP + t % SPP;
                    if ((smooth_check ? !within_1(draw_read_colour[t * 32 +: 32], model_colour[at])
                                      : draw_read_colour[t * 32 +: 32] !== model_colour[at]) ||
                        draw_read_depth[t * 32 +: 32] !== model_depth[at]) begin
                        if (wrong < 5) $display("        wrong sample %0d of pixel (%0d, %0d): colour %h depth %h, expected %h %h",
                            t % SPP, x, y, draw_read_colour[t * 32 +: 32], draw_read_depth[t * 32 +: 32],
                            model_colour[at], model_depth[at]);
                        wrong = wrong + 1;
                    end
                end
            end
            checking = 0;
        end
    endtask

    // start a fresh tile: wipe the other side, swap to it (the model too)
    task fresh_tile;
        integer i;
        begin
            for (i = 0; i < 512; i = i + 1) begin out_quad = i; out_take = 1; tick; end
            out_take = 0;
            swap = 1; tick; swap = 0;
            for (i = 0; i < 64 * 64 * SPP; i = i + 1) begin model_colour[i] = clear_colour; model_depth[i] = 0; end
        end
    endtask

    task set_switches(input t, input dw, input cw);
        begin depth_test = t; depth_write = dw; colour_write = cw; end
    endtask

    integer i, n, coloured, start_clock, clocks, sx, sy;
    integer ex, ey, thin;                                // (the edge-on triangles: the far corner, how thin)

    initial begin
        $display("raster test: triangles -> raster -> tile_memory, against a pixel-by-pixel model");
        @(negedge clk);
        tick; reset = 0; tick;
        fresh_tile; fresh_tile;               // wipe both sides (start-up leftovers)

        // 1. one big triangle, flat depth
        set_switches(1, 1, 1);
        z = 1000; za = 0; zb = 0; colour = 32'hFFFF_0000;
        prepare(5 * 16, 3 * 16, 60 * 16 + 7, 20 * 16 + 3, 18 * 16 + 9, 58 * 16 + 12);
        send(0); finish_drawing;
        wrong = 0; compare_tile;
        coloured = 0; for (i = 0; i < 64 * 64 * SPP; i = i + 1) if (model_colour[i] == 32'hFFFF_0000) coloured = coloured + 1;
        $display("One big triangle (%0d samples inside):", coloured);
        check("samples different from the model", wrong, 0);

        // 2. depth: three overlapping triangles, sent far, near, middle: the near one must win where they overlap
        fresh_tile;
        za = 0; zb = 0;
        z = 100; colour = 32'hFF00_00FF; prepare(0, 0, 64 * 16, 0, 0, 64 * 16);             send(0);   // far
        z = 300; colour = 32'hFF00_FF00; prepare(10 * 16, 10 * 16, 60 * 16, 20 * 16, 20 * 16, 60 * 16); send(0);   // near
        z = 200; colour = 32'hFFFF_FF00; prepare(0, 30 * 16, 64 * 16, 30 * 16, 32 * 16, 64 * 16); send(0);   // middle
        finish_drawing;
        wrong = 0; compare_tile;
        $display("Three overlapping triangles sent far, near, middle (depth test):");
        check("samples different from the model", wrong, 0);

        // 3. forwarding: tiny triangles back to back on the same few quads, alternating near and far
        fresh_tile;
        set_switches(1, 1, 1);
        for (n = 0; n < 400; n = n + 1) begin
            z = 1000 + ($urandom % 2000); za = 0; zb = 0; colour = $urandom;
            prepare(($urandom % 64), ($urandom % 64), 64 + ($urandom % 64), ($urandom % 64), ($urandom % 64), 64 + ($urandom % 64));
            if (usable) send(1);
        end
        finish_drawing;
        wrong = 0; compare_tile;
        $display("400 tiny triangles back to back on the same few quads (the forwarding case):");
        check("samples different from the model", wrong, 0);

        // 4. the switches
        fresh_tile;
        z = 500; za = 0; zb = 0;
        set_switches(1, 1, 1); colour = 32'hFF11_1111; prepare(0, 0, 64 * 16, 0, 0, 64 * 16); send(0);         // solid, far-ish
        set_switches(1, 0, 1); z = 900; colour = 32'h8022_2222; prepare(0, 0, 64 * 16, 64 * 16, 0, 64 * 16); send(0); // see-through: colour, no depth
        set_switches(1, 1, 1); z = 700; colour = 32'hFF33_3333; prepare(0, 16 * 16, 64 * 16, 16 * 16, 0, 32 * 16); send(0); // behind the see-through one: still drawn
        set_switches(1, 1, 0); z = 950; colour = 32'hFF44_4444; prepare(40 * 16, 0, 64 * 16, 0, 64 * 16, 30 * 16); send(0); // depth only
        set_switches(0, 0, 1); z = 1;   colour = 32'hFF55_5555; prepare(0, 0, 20 * 16, 0, 0, 20 * 16); send(0);         // no depth test: always drawn
        finish_drawing;
        wrong = 0; compare_tile;
        $display("The switches (see-through, depth only, no depth test):");
        check("samples different from the model", wrong, 0);

        // 5. random triangles: anywhere (also reaching outside the tile), random depth planes and switches
        fresh_tile;
        wrong = 0;
        for (n = 0; n < 600; n = n + 1) begin
            z = $urandom; za = ($urandom % 2001) - 1000; zb = ($urandom % 2001) - 1000; colour = $urandom;
            set_switches(($urandom % 5) != 0, ($urandom % 4) != 0, ($urandom % 6) != 0);
            sx = ($urandom % 96) - 16; sy = ($urandom % 96) - 16;
            prepare(sx * 16 + $urandom % 16, sy * 16 + $urandom % 16,
                    (sx + ($urandom % 40) - 20) * 16 + $urandom % 16, (sy + ($urandom % 40) - 20) * 16 + $urandom % 16,
                    (sx + ($urandom % 40) - 20) * 16 + $urandom % 16, (sy + ($urandom % 40) - 20) * 16 + $urandom % 16);
            if (usable) send($urandom % 2);
            if (n % 100 == 99) begin finish_drawing; compare_tile; end
        end
        $display("600 random triangles (random planes and switches, partly outside the tile):");
        check("samples different from the model", wrong, 0);

        // 7 (before the speed test). SMOOTH SHADING: triangles whose colour changes across them (random colour planes)
        fresh_tile;
        set_switches(1, 1, 1);
        smooth = 1;  smooth_check = 1;  wrong = 0;
        for (n = 0; n < 40; n = n + 1) begin
            z = 32'h4000_0000 + ($urandom % 32'h1000_0000);  za = ($urandom % 4001) - 2000;  zb = ($urandom % 4001) - 2000;
            for (i = 0; i < 4; i = i + 1) begin
                // a channel that goes from about c0 to c1 across 64 pixels: P = colour x q / 512
                colour_p[i * 32 +: 32] = ($urandom % 256) * (z / 512);
                colour_pa[i * 32 +: 32] = $signed(($urandom % 9) - 4) * (z / 512 / 16);
                colour_pb[i * 32 +: 32] = $signed(($urandom % 9) - 4) * (z / 512 / 16);
            end
            sx = ($urandom % 96) - 16; sy = ($urandom % 64) - 16;
            prepare(sx * 16 + $urandom % 16, sy * 16 + $urandom % 16,
                    (sx + ($urandom % 50) - 25) * 16 + $urandom % 16, (sy + ($urandom % 50) - 25) * 16 + $urandom % 16,
                    (sx + ($urandom % 50) - 25) * 16 + $urandom % 16, (sy + ($urandom % 50) - 25) * 16 + $urandom % 16);
            if (usable) send($urandom % 2);
        end
        finish_drawing;
        compare_tile;
        $display("40 smooth triangles (each channel changing across them; within 1 of P x 512 / q per channel):");
        check("samples different from the model", wrong, 0);

        // 7b (2026-11-16). EDGE-ON triangles: slivers a fraction of a pixel thin, whose colour and depth change by a
        // great deal ACROSS them (as a cube's face seen almost edge-on: its colour planes are that steep). Their
        // pixels' centres are mostly outside the triangle. Each drawn sample must still be within 1 of the model,
        // and no channel may come out far above anything the triangle holds (the white pixels of the lamps demo).
        fresh_tile;
        wrong = 0;
        for (n = 0; n < 60; n = n + 1) begin
            // a long thin triangle: two corners far apart, the third 2 .. 11 sixteenths of a pixel off the line
            sx = 4 + $urandom % 40;  sy = 4 + $urandom % 40;
            ex = sx + 6 + $urandom % 14;  ey = sy + ($urandom % 13) - 6;
            thin = 2 + $urandom % 10;
            z = 32'h4000_0000 + ($urandom % 32'h1000_0000);
            // across the sliver (the steep way) the planes change by a whole colour / a large part of the depth in a
            // fraction of a pixel; along it, gently. The sliver runs mostly across the screen, so "across it" = down
            za = ($urandom % 2001) - 1000;  zb = $signed(($urandom % 2) ? 32'sd40_000_000 : -32'sd40_000_000);
            for (i = 0; i < 4; i = i + 1) begin
                colour_p[i * 32 +: 32] = (40 + $urandom % 60) * (z / 512);
                colour_pa[i * 32 +: 32] = $signed(($urandom % 5) - 2) * (z / 512 / 16);
                colour_pb[i * 32 +: 32] = $signed(($urandom % 2) ? 160 : -160) * (z / 512);
            end
            prepare(sx * 16 + $urandom % 16, sy * 16 + $urandom % 16, ex * 16 + $urandom % 16, ey * 16 + $urandom % 16,
                    ((sx + ex) / 2) * 16 + $urandom % 16, ((sy + ey) / 2) * 16 + 8 + thin);
            if (usable) send(0);
        end
        finish_drawing;
        compare_tile;
        $display("60 edge-on smooth triangles (slivers under a pixel thin, steep colour and depth across them):");
        check("samples different from the model", wrong, 0);

        // 7c (2026-11-16). FLAT AND SMOOTH MIXED, BACK TO BACK: small triangles (a few quads each), each flat or
        // smooth at random, colours from almost nothing to full, so neighbouring quads in the lane belong to
        // different triangles of different kinds and sizes: anything a quad takes from the quad beside it shows.
        fresh_tile;
        wrong = 0;
        for (n = 0; n < 300; n = n + 1) begin
            smooth = $urandom % 2;
            colour = 32'hFF00_0000 | ($urandom & 32'h00FF_FFFF);
            // (near and FAR triangles in turn: a far one's q is small, so its P values are shifted UP in the lane,
            //  and that is where the "too big" check matters: near ones are shifted down and always fit)
            if (n % 2) begin z = 32'h4000_0000 + ($urandom % 32'h1000_0000);  za = ($urandom % 2001) - 1000;  zb = ($urandom % 2001) - 1000; end
            else       begin z = 32'h0010_0000 + ($urandom % 32'h0080_0000);  za = ($urandom % 41) - 20;      zb = ($urandom % 41) - 20; end
            for (i = 0; i < 4; i = i + 1) begin
                // (a channel's size picked first: tiny, middling or full, so P's size differs a lot between triangles)
                case ($urandom % 3)
                    0: colour_p[i * 32 +: 32] = ($urandom % 4) * (z / 512);
                    1: colour_p[i * 32 +: 32] = (60 + $urandom % 60) * (z / 512);
                    default: colour_p[i * 32 +: 32] = (240 + $urandom % 16) * (z / 512);
                endcase
                colour_pa[i * 32 +: 32] = $signed(($urandom % 5) - 2) * (z / 512 / 16);
                colour_pb[i * 32 +: 32] = $signed(($urandom % 5) - 2) * (z / 512 / 16);
                // (one triangle in 5: a colour as steep as an edge-on face's, so some of its quads hold values far
                //  out of range right beside ordinary quads: the lane's "too big" check must use its OWN quad's)
                if (n % 5 == 0) colour_pb[i * 32 +: 32] = $signed(($urandom % 2) ? 900 : -900) * (z / 512);
            end
            sx = 4 + $urandom % 52;  sy = 4 + $urandom % 52;
            prepare(sx * 16 + $urandom % 16, sy * 16 + $urandom % 16,
                    (sx + 1 + $urandom % 4) * 16 + $urandom % 16, (sy + ($urandom % 5) - 2) * 16 + $urandom % 16,
                    (sx + ($urandom % 5) - 2) * 16 + $urandom % 16, (sy + 1 + $urandom % 4) * 16 + $urandom % 16);
            if (usable) send(1);
        end
        finish_drawing;
        compare_tile;
        $display("300 small triangles back to back, flat and smooth mixed, colours tiny to full:");
        check("samples different from the model", wrong, 0);
        smooth = 0;  smooth_check = 0;

        // 6. speed: back to back, one quad per clock
        fresh_tile;
        set_switches(1, 1, 1);
        quads_sent = 0;
        za = 0; zb = 0; colour = 32'hFF66_6666;
        while (!tri_ready) tick;
        start_clock = $time / 10 + 1;                    // the stopwatch starts at the tick that takes the first one
        for (n = 0; n < 50; n = n + 1) begin
            z = 10 + n;
            prepare(($urandom % 48) * 16, ($urandom % 48) * 16, ($urandom % 64) * 16, ($urandom % 64) * 16,
                    ($urandom % 64) * 16, ($urandom % 64) * 16);
            if (usable) send(1);
        end
        tri_valid = 0;
        while (raster.walking) tick;
        clocks = $time / 10 - start_clock;
        $display("Speed, 50 triangles back to back:");
`ifndef PAUSES          //(with pauses the walker is meant to lose clocks)
        if (SPEED == 0) check("clocks taken minus quads walked (0 = one quad every clock)", clocks - quads_sent, 0);
        else begin
            check("(speed-ups on) clocks taken no more than the quads of the boxes", clocks <= quads_sent, 1);
            $display("        (%0d clocks for %0d quads)", clocks, quads_sent);
        end
`else
        $display("  (with PAUSES: %0d clocks for %0d quads; the walker was paused on %0d clocks of the whole run)", clocks, quads_sent, paused_clocks);
`endif

        $display("After each drawing:");
        check("writes after the raster said it was done (not busy)", late_writes, 0);
        check("texture outputs whose mask or colours are not the colour write's of 6 ticks before", late_wrong, 0);
        check("  (quads checked that way: at least 5,000)", late_checked >= 5000, 1);
        $display("  (%0d quads checked that way)", late_checked);
        $display("");
        if (failures == 0) $display("PASSED: every check is right");
        else               $display("FAILED: %0d check(s) wrong", failures);
        $finish;
    end

    // a watchdog
    initial begin
        #200_000_000;
        $display("  FAIL  stuck at time %0d ns", $time);
        $finish;
    end

endmodule
