// raster_speed_tb.v (2026-11-21, the raster speed-ups: docs/RASTER_SPEEDUPS_PLAN.md)
// THE RASTER OF BEFORE AGAINST THE NEW ONE, SIDE BY SIDE. The raster as it was before the speed-ups (raster_old:
// git 347e285's raster.v with its module renamed, made by run_tests.sh into build/raster_old.v) and the new raster
// get the same list of triangles; each draws into its own small depth memory (a read takes one clock, as tile_bank)
// and takes the triangles at its own pace. What each one hands on is caught as three streams:
//   the texture outputs (every quad with something drawn: its quad, mask, colour, fog part, blend mode, texture slot,
//   level, 4 x (u, v)), the depth writes (quad, mask, the written depths), the colour writes (quad, mask, colour).
// The new raster's streams must be EXACTLY the old one's, in the same order (the old one's quads with nothing drawn
// hand nothing on, so they are not in its streams). SPEED (bit 0 = A, the group jump; bit 1 = B, coarse depth) sets
// the new raster's switches. With SPEED = 0 both get the same pauses and must be equal on EVERY output on EVERY clock.
// Also checked on every clock: the walker's 8 copies hold what its own bits hold; the far bounds of the 8 quads the
// walker reads are at or below the top 16 bits of each of their stored depths (except right after a write without
// the depth test, which may move depths farther: B is off then).
// The triangles: random ones in a 64 x 32 tile (made as raster_equal_tb.v makes them), slivers, long thin ones,
// tiny ones, boxes 1 quad wide or 1 row tall, LAYERS (big triangles over the whole tile drawn nearest-first, so later
// ones are hidden: what B skips), the same triangle twice (the strict "closer" rule: the second must stay hidden),
// edge-on ones (huge depth steps: no B), depths near 0 and near 2^32, every mix of the depth / colour switches (some
// with the depth write but no depth test), smooth / fogged / textured, back to back and with gaps, PAUSE at random;
// and the tile is swapped (the memories wiped) every 120 triangles.
`timescale 1ns / 1ps

module raster_speed_tb;

    parameter SPEED = 3;                      // the new raster's switches: bit 0 = speed_a, bit 1 = speed_b
    parameter N = 2400;                       // triangles
    parameter SEED = 1;
    localparam SLOTS = 8, SPP = 2;
    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;

    // ================================ the list of triangles ================================
    reg [4:0] L_qx0 [0:N-1];  reg [4:0] L_qx1 [0:N-1];  reg [4:0] L_qy0 [0:N-1];  reg [4:0] L_qy1 [0:N-1];
    reg [119:0] L_e [0:N-1];  reg [119:0] L_a [0:N-1];  reg [119:0] L_b [0:N-1];  reg [119:0] L_g [0:N-1];
    reg [31:0] L_z [0:N-1];   reg [31:0] L_za [0:N-1];  reg [31:0] L_zb [0:N-1];  reg [31:0] L_zr [0:N-1];
    reg L_zsafe [0:N-1];
    reg [31:0] L_colour [0:N-1];
    reg [1:0] L_flat [0:N-1];                 // {fogged, smooth}
    reg [383:0] L_planes [0:N-1];             // colour_p, pa, pb
    reg [2:0] L_switches [0:N-1];             // {depth_test, depth_write, colour_write}
    reg [3*SLOTS*28-1:0] L_slot_edge [0:N-1];
    reg [SLOTS*32-1:0] L_slot_depth [0:N-1];
    reg [14:0] L_tex [0:N-1];                 // {textured, slot, shift, steep}... as {steep, shift, slot, textured}
    reg [161:0] L_uv [0:N-1];                 // tex_u, tex_v, ua, ub, va, vb
    reg [7:0] L_gap [0:N-1];                  // clocks with nothing offered before this triangle
    reg L_swap [0:N-1];                       // the tile is swapped before this triangle

    // ================================ the two rasters ================================
    integer i_old = 0, i_new = 0;             // the triangle each one is offered
    reg v_old = 0, v_new = 0;                 // offered (tri_valid)
    reg pause_old = 0, pause_new = 0;
    reg [23:0] fog_colour = 0;
    reg fog_table_write = 0;  reg [7:0] fog_table_row = 0;  reg [15:0] fog_table_word = 0;
    reg swap = 0;
    reg [SLOTS*32-1:0] read_old = 0, read_new = 0;
    localparam OUTS = 833;
    wire [OUTS-1:0] a, b;                     // a = the raster of before, b = the new one (bit places as raster_equal_tb)

`define TRI_PORTS(o, ix, valid, pz, rd) ( \
        .clk(clk), .reset(reset), .tri_valid(valid), .tri_ready(o[0]), .pause(pz), \
        .box_qx0(L_qx0[ix]), .box_qx1(L_qx1[ix]), .box_qy0(L_qy0[ix]), .box_qy1(L_qy1[ix]), \
        .e0(L_e[ix][0 +: 40]), .e1(L_e[ix][40 +: 40]), .e2(L_e[ix][80 +: 40]), \
        .a0(L_a[ix][0 +: 40]), .a1(L_a[ix][40 +: 40]), .a2(L_a[ix][80 +: 40]), \
        .b0(L_b[ix][0 +: 40]), .b1(L_b[ix][40 +: 40]), .b2(L_b[ix][80 +: 40]), \
        .z(L_z[ix]), .za(L_za[ix]), .zb(L_zb[ix]), .colour(L_colour[ix]), .smooth(L_flat[ix][0]), .fogged(L_flat[ix][1]), \
        .fog_colour(fog_colour), .fog_table_write(fog_table_write), .fog_table_row(fog_table_row), .fog_table_word(fog_table_word), \
        .colour_p(L_planes[ix][0 +: 128]), .colour_pa(L_planes[ix][128 +: 128]), .colour_pb(L_planes[ix][256 +: 128]), \
        .depth_test(L_switches[ix][2]), .depth_write(L_switches[ix][1]), .colour_write(L_switches[ix][0]), \
        .blend(L_colour[ix][9:8]), .tex_blend(o[831 +: 2]), \
        .slot_edge(L_slot_edge[ix]), .slot_depth(L_slot_depth[ix]), \
        .textured(L_tex[ix][0]), .texture_slot(L_tex[ix][8:1]), .texture_shift(L_tex[ix][13:9]), .texture_steep(L_tex[ix][14]), \
        .tex_u(L_uv[ix][0 +: 27]), .tex_v(L_uv[ix][27 +: 27]), .tex_ua(L_uv[ix][54 +: 27]), .tex_ub(L_uv[ix][81 +: 27]), \
        .tex_va(L_uv[ix][108 +: 27]), .tex_vb(L_uv[ix][135 +: 27]), \
        .busy(o[1]), .tex_drawn(o[2 +: 8]), .tex_quad(o[10 +: 10]), .tex_colour(o[20 +: 32]), .tex_fog(o[799 +: 32]), .tex_textured(o[52]), \
        .tex_slot(o[53 +: 8]), .tex_level(o[61 +: 4]), .tex_pu(o[65 +: 88]), .tex_pv(o[153 +: 88]), \
        .draw_read_quad(o[241 +: 10]), .draw_read_depth(rd), .draw_write_quad(o[251 +: 10]), \
        .colour_write_quad(o[261 +: 10]), .colour_write_enable(o[271 +: 8]), .depth_write_enable(o[279 +: 8]), \
        .draw_write_colour(o[287 +: 256]), .draw_write_depth(o[543 +: 256])

    // (the last triangle's numbers stay on the ports once the list is used up: index N - 1)
    wire [31:0] ix_old = (i_old < N) ? i_old : N - 1;
    wire [31:0] ix_new = (i_new < N) ? i_new : N - 1;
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
    raster_old old_one `TRI_PORTS(a, ix_old, v_old, pause_old, read_old));
    raster dut `TRI_PORTS(b, ix_new, v_new, pause_new, read_new),
        .g0(L_g[ix_new][0 +: 40]), .g1(L_g[ix_new][40 +: 40]), .g2(L_g[ix_new][80 +: 40]),
        .z_reach(L_zr[ix_new]), .z_safe(L_zsafe[ix_new]),
        .tex_lane({lane_of(L_uv[ix_new][108 +: 27], L_uv[ix_new][135 +: 27]), lane_of(L_uv[ix_new][54 +: 27], L_uv[ix_new][81 +: 27])}),
        .first_bits({({1'b0, L_qx0[ix_new]} + 6'd3 < {1'b0, L_qx1[ix_new]}), (L_qx0[ix_new][1:0] == 2'd0),
                     ($signed(L_a[ix_new][80 +: 40]) > 0), ($signed(L_a[ix_new][40 +: 40]) > 0), ($signed(L_a[ix_new][0 +: 40]) > 0)}),
        .speed_a(SPEED[0] ? 1'b1 : 1'b0), .speed_b(SPEED[1] ? 1'b1 : 1'b0), .swap(swap));

    // ================================ the depth memories (a read takes one clock) ================================
    reg [SLOTS*32-1:0] mem_old [0:1023];
    reg [SLOTS*32-1:0] mem_new [0:1023];
    integer q, n, s;
    reg wiping = 0;
    initial for (q = 0; q < 1024; q = q + 1) begin mem_old[q] = 0; mem_new[q] = 0; end
    always @(posedge clk) begin
        read_old <= mem_old[a[241 +: 10]];
        read_new <= mem_new[b[241 +: 10]];
        for (n = 0; n < SLOTS; n = n + 1) begin
            if (a[279 + n]) mem_old[a[251 +: 10]][n * 32 +: 32] <= a[543 + n * 32 +: 32];
            if (b[279 + n]) mem_new[b[251 +: 10]][n * 32 +: 32] <= b[543 + n * 32 +: 32];
        end
    end

    // ================================ the streams: caught and compared ================================
    localparam R = 1 << 17;                   // the ring: the faster raster's events wait here for the other's
    localparam TW = 273, DW = 274, CW = 50;
    reg [TW-1:0] ring_t [0:R-1];
    reg [DW-1:0] ring_d [0:R-1];
    reg [CW-1:0] ring_c [0:R-1];
    integer nt_old = 0, nt_new = 0, nd_old = 0, nd_new = 0, nc_old = 0, nc_new = 0;
    integer wrong_t = 0, wrong_d = 0, wrong_c = 0, too_far = 0;
    function [TW-1:0] tex_event(input [OUTS-1:0] o);
        tex_event = {o[10 +: 10], o[2 +: 8], o[20 +: 32], o[799 +: 32], o[831 +: 2], o[52], o[53 +: 8], o[61 +: 4], o[65 +: 88], o[153 +: 88]};
    endfunction
    function [DW-1:0] depth_event(input [OUTS-1:0] o);
        integer t;
        reg [255:0] d;
        begin
            for (t = 0; t < 8; t = t + 1) d[t * 32 +: 32] = o[279 + t] ? o[543 + t * 32 +: 32] : 32'd0;
            depth_event = {o[251 +: 10], o[279 +: 8], d};
        end
    endfunction
    function [CW-1:0] colour_event(input [OUTS-1:0] o);
        colour_event = {o[261 +: 10], o[271 +: 8], o[287 +: 32]};       //(every slot gets the quad's one colour)
    endfunction
    always @(posedge clk) if (!reset) begin
        // the texture outputs
        if (a[2 +: 8] != 0) begin
            if (nt_old < nt_new) begin if (ring_t[nt_old % R] !== tex_event(a)) begin wrong_t = wrong_t + 1;
                if (wrong_t <= 5) $display("  WRONG texture output %0d (quad %0d): before %h, new %h", nt_old, a[10 +: 10], tex_event(a), ring_t[nt_old % R]); end end
            else ring_t[nt_old % R] = tex_event(a);
            nt_old = nt_old + 1;
        end
        if (b[2 +: 8] != 0) begin
            if (nt_new < nt_old) begin if (ring_t[nt_new % R] !== tex_event(b)) begin wrong_t = wrong_t + 1;
                if (wrong_t <= 5) $display("  WRONG texture output %0d (quad %0d): before %h, new %h", nt_new, b[10 +: 10], ring_t[nt_new % R], tex_event(b)); end end
            else ring_t[nt_new % R] = tex_event(b);
            nt_new = nt_new + 1;
        end
        // the depth writes
        if (a[279 +: 8] != 0) begin
            if (nd_old < nd_new) begin if (ring_d[nd_old % R] !== depth_event(a)) begin wrong_d = wrong_d + 1;
                if (wrong_d <= 5) $display("  WRONG depth write %0d: before quad %0d mask %b, new quad %0d mask %b", nd_old,
                                           a[251 +: 10], a[279 +: 8], ring_d[nd_old % R][264 +: 10], ring_d[nd_old % R][256 +: 8]); end end
            else ring_d[nd_old % R] = depth_event(a);
            nd_old = nd_old + 1;
        end
        if (b[279 +: 8] != 0) begin
            if (nd_new < nd_old) begin if (ring_d[nd_new % R] !== depth_event(b)) begin wrong_d = wrong_d + 1;
                if (wrong_d <= 5) $display("  WRONG depth write %0d: before quad %0d mask %b, new quad %0d mask %b", nd_new,
                                           ring_d[nd_new % R][264 +: 10], ring_d[nd_new % R][256 +: 8], b[251 +: 10], b[279 +: 8]); end end
            else ring_d[nd_new % R] = depth_event(b);
            nd_new = nd_new + 1;
        end
        // the colour writes
        if (a[271 +: 8] != 0) begin
            if (nc_old < nc_new) begin if (ring_c[nc_old % R] !== colour_event(a)) wrong_c = wrong_c + 1; end
            else ring_c[nc_old % R] = colour_event(a);
            nc_old = nc_old + 1;
        end
        if (b[271 +: 8] != 0) begin
            if (nc_new < nc_old) begin if (ring_c[nc_new % R] !== colour_event(b)) wrong_c = wrong_c + 1; end
            else ring_c[nc_new % R] = colour_event(b);
            nc_new = nc_new + 1;
        end
        if (nt_new - nt_old >= R || nt_old - nt_new >= R || nd_new - nd_old >= R || nd_old - nd_new >= R) too_far = too_far + 1;
    end

`ifdef LANE_DEBUG
    reg [95:0] lane_ring [0:R-1];
    integer nl_old = 0, nl_new = 0, wrong_l = 0;
    always @(posedge clk) if (!reset) begin
        if (old_one.test_valid && old_one.test_inside != 0) begin
            if (nl_old < nl_new) begin if (lane_ring[nl_old % R] !== {old_one.test_quad, old_one.ln_fogged, old_one.ln_q, old_one.z_now, old_one.test_inside}) begin wrong_l = wrong_l + 1;
                if (wrong_l <= 8) $display("  LANE %0d t=%0t old quad %0d fog %b q %h z %h ins %b | new %h", nl_old, $time, old_one.test_quad, old_one.ln_fogged, old_one.ln_q, old_one.z_now, old_one.test_inside, lane_ring[nl_old % R]); end end
            else lane_ring[nl_old % R] = {old_one.test_quad, old_one.ln_fogged, old_one.ln_q, old_one.z_now, old_one.test_inside};
            nl_old = nl_old + 1;
        end
        if (dut.test_valid && dut.test_inside != 0) begin
            if (nl_new < nl_old) begin if (lane_ring[nl_new % R] !== {dut.test_quad, dut.ln_fogged, dut.ln_q, dut.z_now, dut.test_inside}) begin wrong_l = wrong_l + 1;
                if (wrong_l <= 8) $display("  LANE %0d t=%0t new quad %0d fog %b q %h z %h ins %b | old %h", nl_new, $time, dut.test_quad, dut.ln_fogged, dut.ln_q, dut.z_now, dut.test_inside, lane_ring[nl_new % R]); end end
            else lane_ring[nl_new % R] = {dut.test_quad, dut.ln_fogged, dut.ln_q, dut.z_now, dut.test_inside};
            nl_new = nl_new + 1;
        end
    end
`endif
    // ================================ SPEED = 0: every output on every clock ================================
    integer clocks = 0, different_clocks = 0;
    always @(posedge clk) if (!reset) begin
        clocks = clocks + 1;
        if (SPEED == 0 && a !== b) begin
            different_clocks = different_clocks + 1;
            if (different_clocks <= 5) $display("  DIFFERENT at %0t: before %h", $time, a ^ b);
        end
    end

    // ================================ the walker's copies; the far bounds ================================
    integer copy_wrong = 0, bound_wrong = 0, bounds_checked = 0, bounds_nonzero = 0;
    integer last_lowering [0:1023];           // the clock of each quad's last depth write without the depth test
    initial for (q = 0; q < 1024; q = q + 1) last_lowering[q] = -100;
    genvar gc;
    generate for (gc = 0; gc < 8; gc = gc + 1) begin : copies
        always @(negedge clk) if (!reset)
            if (dut.walker_copy[gc].walking_c !== dut.walking || dut.walker_copy[gc].pause_c !== dut.pause_here ||
                (dut.walking && (dut.walker_copy[gc].row_end_c !== dut.at_row_end || dut.walker_copy[gc].last_row_c !== dut.on_last_row ||
                                 dut.walker_copy[gc].skip_c !== dut.skip_here || dut.walker_copy[gc].jump_c !== dut.jump_here))) begin
                copy_wrong = copy_wrong + 1;
                if (copy_wrong <= 5) $display("  WRONG: walker copy %0d differs from the walker's own bits at %0t", gc, $time);
            end
    end endgenerate
    // far bounds: the 8 quads read this clock (groups G + 1 and G + 2 of the walker's row), against the memory
    function [15:0] bound_of(input integer quad);       // the GROUP bound the walker uses for a quad's group (0: not valid)
        integer gx, row;
        begin
            gx = (quad % 32) / 4;  row = quad / 32 % 16;
            case (gx)
                0: bound_of = dut.group_bank[0].valid[row] ? dut.group_bank[0].bound[row] : 16'd0;
                1: bound_of = dut.group_bank[1].valid[row] ? dut.group_bank[1].bound[row] : 16'd0;
                2: bound_of = dut.group_bank[2].valid[row] ? dut.group_bank[2].bound[row] : 16'd0;
                3: bound_of = dut.group_bank[3].valid[row] ? dut.group_bank[3].bound[row] : 16'd0;
                4: bound_of = dut.group_bank[4].valid[row] ? dut.group_bank[4].bound[row] : 16'd0;
                5: bound_of = dut.group_bank[5].valid[row] ? dut.group_bank[5].bound[row] : 16'd0;
                6: bound_of = dut.group_bank[6].valid[row] ? dut.group_bank[6].bound[row] : 16'd0;
                7: bound_of = dut.group_bank[7].valid[row] ? dut.group_bank[7].bound[row] : 16'd0;
                default: bound_of = 16'd0;
            endcase
        end
    endfunction
    integer bq, bx, bt;
    reg [15:0] bv;
    always @(negedge clk) if (!reset && !wiping) begin
        for (bx = 4 + clocks % 4; bx < 12; bx = bx + 4) begin          //(2 of the 8 each clock, in turn)
            bq = dut.qy * 32 + (dut.qx / 4) * 4 + bx;
            if ((dut.qx / 4) * 4 + bx < 32 && clocks - last_lowering[bq] > 12) begin
                bv = bound_of(bq);
                bounds_checked = bounds_checked + 1;
                if (bv != 0) bounds_nonzero = bounds_nonzero + 1;
                for (bt = 0; bt < 8; bt = bt + 1)
                    if (bv > mem_new[bq][bt * 32 + 16 +: 16]) begin
                        bound_wrong = bound_wrong + 1;
                        if (bound_wrong <= 5) $display("  WRONG far bound of quad %0d: %h, its slot %0d holds %h", bq, bv, bt, mem_new[bq][bt * 32 +: 32]);
                    end
            end
        end
    end
    always @(posedge clk) if (b[279 +: 8] != 0 && !dut.w_depth_test) last_lowering[b[251 +: 10]] = clocks;

    // ================================ the speed-ups at work (counted) ================================
    integer walked_old = 0, walked_new = 0, skips = 0, jumps = 0, jumps_b = 0;
    always @(posedge clk) if (!reset) begin
        if (old_one.walking && !old_one.pause_here) walked_old = walked_old + 1;
        if (dut.walking && !dut.pause_here) begin
            walked_new = walked_new + 1;
            if (dut.skip_here) skips = skips + 1;
            else if (dut.jump_here) jumps = jumps + 1;
        end
        //(a jump that A alone would not have made: its group isn't outside an edge)
        if (dut.walking && !dut.pause_here && !dut.skip_here && dut.jump_here && !dut.g_now[0][32] && !dut.g_now[1][32] && !dut.g_now[2][32])
            jumps_b = jumps_b + 1;
    end

    // ================================ pause: at random, in moods; the same for both with SPEED = 0 ================================
    integer mood_old = 0, mood_new = 0, pclock = 0;
    function pause_in(input integer mood, input integer c);
        case (mood)
            0: pause_in = (($urandom & 15) == 0);
            1: pause_in = $urandom;
            2: pause_in = ((c % 64) < 40);
            3: pause_in = (($urandom & 3) != 0);
            default: pause_in = 0;
        endcase
    endfunction
    reg p_one;
    always @(posedge clk) begin
        pclock = pclock + 1;
        if (pclock % 400 == 0) begin mood_old = $urandom % 7;  mood_new = $urandom % 7; end
        p_one = pause_in(mood_old, pclock);
        pause_old <= p_one;
        pause_new <= (SPEED == 0) ? p_one : pause_in(mood_new, pclock);     //(SPEED = 0: the very same bit)
    end

    // ================================ handing the triangles over ================================
    integer gap_old = 0, gap_new = 0, swapped_to = 0;
    reg go = 0;                               //(the fog's settings are in: they never change while drawing, as in the GPU)
    always @(posedge clk) if (!reset && go) begin
        // a triangle offered is taken on a tick where tri_ready = 1
        if (v_old && a[0]) begin v_old <= 0; i_old <= i_old + 1; gap_old <= (i_old + 1 < N) ? L_gap[i_old + 1] : 0; end
        else if (!v_old && i_old < N && (!L_swap[i_old] || swapped_to >= i_old)) begin
            if (gap_old > 0) gap_old <= gap_old - 1;
            else v_old <= 1;
        end
        if (v_new && b[0]) begin v_new <= 0; i_new <= i_new + 1; gap_new <= (i_new + 1 < N) ? L_gap[i_new + 1] : 0; end
        else if (!v_new && i_new < N && (!L_swap[i_new] || swapped_to >= i_new)) begin
            if (gap_new > 0) gap_new <= gap_new - 1;
            else v_new <= 1;
        end
    end

    // ================================ making the triangles (as raster_equal_tb.v's "setup") ================================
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
    // THE REACHES, as card prep works them out (raster.v: THE GROUP JUMP AND COARSE DEPTH)
    function signed [39:0] reach_of(input signed [39:0] ea, input signed [39:0] eb);
        reg signed [39:0] p;
        begin
            p = ((ea >>> 4) + (eb >>> 4)) <<< 2;
            reach_of = ((ea > 0) ? 6 * ea : 40'sd0) + ((ea > 0) ? ea : 40'sd0) + ((eb > 0) ? eb : 40'sd0) + ((p < 0) ? -p : p);
        end
    endfunction

    integer vx [0:2];
    integer vy [0:2];
    reg usable;
    reg [4:0] bqx0, bqx1, bqy0, bqy1;
    reg signed [39:0] te0, te1, te2, ta0, ta1, ta2, tb0, tb1, tb2;
    reg [31:0] tz;  reg signed [31:0] tza, tzb;
    reg [3*SLOTS*28-1:0] t_edge;
    reg [SLOTS*32-1:0] t_depth;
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
            bqx0 = minx / 2; bqx1 = maxx / 2; bqy0 = miny / 2; bqy1 = maxy / 2;
            px = bqx0 * 2 * 16 + 8;  py = bqy0 * 2 * 16 + 8;
            te0 = edge_at(vx[1], vy[1], vx[2], vy[2], px, py);
            te1 = edge_at(vx[2], vy[2], vx[0], vy[0], px, py);
            te2 = edge_at(vx[0], vy[0], vx[1], vy[1], px, py);
            ta0 = -(vy[2] - vy[1]) * 16;  tb0 = (vx[2] - vx[1]) * 16;
            ta1 = -(vy[0] - vy[2]) * 16;  tb1 = (vx[0] - vx[2]) * 16;
            ta2 = -(vy[1] - vy[0]) * 16;  tb2 = (vx[1] - vx[0]) * 16;
            for (t = 0; t < SLOTS; t = t + 1) begin
                pix = t / SPP;  smp = t % SPP;  right = pix % 2;  down = pix / 2;
                t_edge[(0 * SLOTS + t) * 28 +: 28] = right * ta0 + down * tb0 + (ta0 * sample_d(smp) + tb0 * sample_d(smp)) / 16;
                t_edge[(1 * SLOTS + t) * 28 +: 28] = right * ta1 + down * tb1 + (ta1 * sample_d(smp) + tb1 * sample_d(smp)) / 16;
                t_edge[(2 * SLOTS + t) * 28 +: 28] = right * ta2 + down * tb2 + (ta2 * sample_d(smp) + tb2 * sample_d(smp)) / 16;
                t_depth[t * 32 +: 32] = right * tza + down * tzb + ((tza * sample_d(smp) + tzb * sample_d(smp) + 8) >>> 4);
            end
        end
    endtask

    // put the prepared triangle into the list at place k (with its reaches, as card prep makes them)
    reg signed [63:0] m, span, za64, zb64, q0, q1;
    reg [2:0] sw;
    reg [31:0] r1, r2;  reg signed [31:0] r3;
    task keep(input integer k);
        integer h;
        begin
            L_qx0[k] = bqx0; L_qx1[k] = bqx1; L_qy0[k] = bqy0; L_qy1[k] = bqy1;
            L_e[k] = {te2, te1, te0};  L_a[k] = {ta2, ta1, ta0};  L_b[k] = {tb2, tb1, tb0};
            L_g[k] = {te2 + reach_of(ta2, tb2), te1 + reach_of(ta1, tb1), te0 + reach_of(ta0, tb0)};
            L_z[k] = tz;  L_za[k] = tza;  L_zb[k] = tzb;
            L_slot_edge[k] = t_edge;  L_slot_depth[k] = t_depth;
            za64 = tza;  zb64 = tzb;
            q0 = $signed(t_depth[0 +: 32]);  q1 = $signed(t_depth[32 +: 32]);
            m = ((za64 > 0) ? 23 * za64 : 0) + ((zb64 > 0) ? zb64 : 0) + ((za64 + zb64 < 0) ? q0 : q1);
            L_zr[k] = tz + m[31:0];
            span = 128 * ((za64 < 0) ? -za64 : za64) + 32 * ((zb64 < 0) ? -zb64 : zb64) + 1;
            L_zsafe[k] = ({32'd0, tz} >= span) && ({32'd0, tz} + span < 64'h1_0000_0000);
            L_colour[k] = $urandom;
            L_flat[k] = $urandom;
            for (h = 0; h < 4; h = h + 1) begin
                L_planes[k][h * 32 +: 32] = $urandom;
                L_planes[k][128 + h * 32 +: 32] = ($urandom % 2) ? $urandom : $signed($urandom) >>> (8 + $urandom % 16);
                L_planes[k][256 + h * 32 +: 32] = ($urandom % 2) ? $urandom : $signed($urandom) >>> (8 + $urandom % 16);
            end
            L_switches[k] = sw;
            r1 = $urandom;
            L_tex[k] = {($urandom % 8 == 0), r1[4:0], r1[12:5], r1[13]};      //{steep, shift, slot, textured}
            r1 = $urandom;  r2 = $urandom;
            L_uv[k][0 +: 27] = r1[26:0];  L_uv[k][27 +: 27] = r2[26:0];
            for (h = 0; h < 4; h = h + 1) begin
                r3 = $signed($urandom) >>> (5 + $urandom % 20);
                L_uv[k][54 + h * 27 +: 27] = r3[26:0];
            end
            L_gap[k] = ($urandom % 3 == 0) ? 1 + $urandom % 30 : 0;
            L_swap[k] = (k % 120 == 0) && (k > 0);
        end
    endtask

    function integer spot(input integer size);           // a corner's place: in the tile, now and then well outside it
        spot = ($urandom % 8 == 0) ? $signed($urandom % (size * 4)) - size * 2 + size / 2 : $urandom % size;
    endfunction

    integer k, kind, sx, sy, kinds_made [0:15], safe_made = 0, lowering_made = 0;
    reg [31:0] layer_z;
    initial begin
        for (k = 0; k < SEED * 1000; k = k + 1) if ($urandom == 0) ;      //(another SEED: another list)
        for (k = 0; k < 16; k = k + 1) kinds_made[k] = 0;
        layer_z = 32'h8000_0000;
        for (k = 0; k < N; k = k + 1) begin
            usable = 0;
            while (!usable) begin
                kind = $urandom % 16;
                sx = spot(1024);  sy = spot(512);
                tz = $urandom;  tza = $signed($urandom % 4001) - 2000;  tzb = $signed($urandom % 4001) - 2000;
                if ($urandom % 4 == 0) begin tza = $urandom;  tzb = $urandom; end
                if (kind == 0)              // a thin sliver
                    prepare(sx, sy, sx + $signed($urandom % 1200) - 600, sy + $signed($urandom % 600) - 300,
                            sx + $signed($urandom % 24) - 12, sy + $signed($urandom % 24) - 12);
                else if (kind < 4)          // a small one
                    prepare(sx, sy, sx + $signed($urandom % 160) - 80, sy + $signed($urandom % 160) - 80,
                            sx + $signed($urandom % 160) - 80, sy + $signed($urandom % 160) - 80);
                else if (kind < 6)          // anywhere
                    prepare(sx, sy, spot(1024), spot(512), spot(1024), spot(512));
                else if (kind == 6)         // tiny: within 2 pixels
                    prepare(sx, sy, sx + $signed($urandom % 33) - 16, sy + $signed($urandom % 33) - 16,
                            sx + $signed($urandom % 33) - 16, sy + $signed($urandom % 33) - 16);
                else if (kind == 7)         // long and thin, across the tile
                    prepare(-200 + $urandom % 100, $urandom % 512, 1200 + $urandom % 100, $urandom % 512,
                            -200 + $urandom % 100 + $signed($urandom % 64) - 32, $urandom % 512 + $signed($urandom % 64) - 32);
                else if (kind < 12) begin   // a LAYER: over most of the tile, each one a little farther (nearest first)
                    //(each 2^17 .. 2^19 farther: the far bounds keep a depth's top 16 bits)
                    layer_z = layer_z - (32'h2_0000 + $urandom % 32'h6_0000);
                    if (layer_z < 32'h1000_0000) layer_z = 32'h8000_0000;
                    tz = layer_z;  tza = $signed($urandom % 81) - 40;  tzb = $signed($urandom % 81) - 40;
                    if ($urandom % 2) prepare(-300 - $urandom % 400, -300 - $urandom % 300, 1400 + $urandom % 400, -200 - $urandom % 200,
                                              -200 - $urandom % 400, 800 + $urandom % 400);
                    else prepare(spot(1024) - 512, spot(512) - 256, spot(1024) + 512, spot(512), spot(1024), spot(512) + 512);
                end else if (kind == 12 && k > 0) begin    // the triangle before, again (the same depths: it stays hidden)
                    vx[0] = vx[0]; usable = 1;
                end else if (kind == 13) begin             // edge-on: huge depth steps
                    tza = $urandom;  tzb = $urandom;
                    prepare(sx, sy, spot(1024), spot(512), spot(1024), spot(512));
                end else if (kind == 14) begin             // a box 1 quad wide or 1 row tall
                    if ($urandom % 2) prepare(sx, sy, sx + $urandom % 30, sy + 300 + $urandom % 300, sx + $urandom % 30, sy - 300);
                    else prepare(sx, sy, sx + 600 + $urandom % 400, sy + $urandom % 30, sx - 400, sy + $urandom % 30);
                end else begin                             // depths near 0 or near 2^32
                    tz = ($urandom % 2) ? $urandom % 200000 : 32'hFFFF_FFFF - $urandom % 200000;
                    tza = $signed($urandom % 801) - 400;  tzb = $signed($urandom % 801) - 400;
                    prepare(sx, sy, spot(1024), spot(512), spot(1024), spot(512));
                end
            end
            kinds_made[kind] = kinds_made[kind] + 1;
            case ($urandom % 400)
                0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23:
                          sw = 3'b101;               // see-through: the depth test, no depth write
                24, 25:   sw = 3'b011;               // the depth write WITHOUT the depth test (B stops for the tile)
                26, 27, 28, 29, 30, 31, 32, 33:
                          sw = 3'b001;               // no depth test, no depth write
                34, 35, 36, 37, 38, 39, 40, 41:
                          sw = 3'b110;               // depth only
                42, 43, 44, 45, 46, 47, 48, 49:
                          sw = $urandom;
                default:  sw = 3'b111;
            endcase
            if (kind == 12 && k > 0) begin           // an exact copy of the one before (switches too, if solid)
                L_qx0[k] = L_qx0[k-1]; L_qx1[k] = L_qx1[k-1]; L_qy0[k] = L_qy0[k-1]; L_qy1[k] = L_qy1[k-1];
                L_e[k] = L_e[k-1]; L_a[k] = L_a[k-1]; L_b[k] = L_b[k-1]; L_g[k] = L_g[k-1];
                L_z[k] = L_z[k-1]; L_za[k] = L_za[k-1]; L_zb[k] = L_zb[k-1]; L_zr[k] = L_zr[k-1]; L_zsafe[k] = L_zsafe[k-1];
                L_slot_edge[k] = L_slot_edge[k-1]; L_slot_depth[k] = L_slot_depth[k-1];
                L_colour[k] = $urandom; L_flat[k] = L_flat[k-1]; L_planes[k] = L_planes[k-1]; L_switches[k] = 3'b111;
                L_tex[k] = L_tex[k-1]; L_uv[k] = L_uv[k-1]; L_gap[k] = $urandom % 3; L_swap[k] = (k % 120 == 0);
            end else
                keep(k);
            safe_made = safe_made + (L_zsafe[k] && L_switches[k][2]);
            lowering_made = lowering_made + (L_switches[k] == 3'b011 || L_switches[k] == 3'b010);
        end
    end

    // ================================ the run ================================
    integer t0, done_old = -1, done_new = -1;
    initial begin
        $display("raster speed-ups: the raster of before against the new one (SPEED = %0d: A %0s, B %0s), %0d triangles",
                 SPEED, SPEED[0] ? "on" : "off", SPEED[1] ? "on" : "off", N);
        repeat (3) @(posedge clk);
        #1 reset = 0;
        for (k = 0; k < 256; k = k + 1) begin            // the fog table: random words
            fog_table_write = 1;  fog_table_row = k;  fog_table_word = $urandom;
            @(posedge clk); #1;
        end
        fog_table_write = 0;  fog_colour = $urandom;
        go = 1;
        t0 = clocks;
        while (i_old < N || i_new < N || a[1] || b[1]) begin
            @(posedge clk); #1;
            if (i_old >= N && !a[1] && done_old < 0) done_old = clocks - t0;
            if (i_new >= N && !b[1] && done_new < 0) done_new = clocks - t0;
            // THE SWAP: both have drawn every triangle before the next swap place, and are idle: wipe, swap
            if (swapped_to < i_old && i_old == i_new && i_old < N && L_swap[i_old] && !v_old && !v_new && !a[1] && !b[1]) begin
                repeat (8) @(posedge clk);
                #1;
                wiping = 1;
                for (q = 0; q < 1024; q = q + 1) begin mem_old[q] = 0; mem_new[q] = 0; end
                swap = 1;  @(posedge clk); #1;  swap = 0;
                @(posedge clk); #1;  wiping = 0;
                swapped_to = i_old;
            end
        end
        if (done_old < 0) done_old = clocks - t0;
        if (done_new < 0) done_new = clocks - t0;
        repeat (50) @(posedge clk);
        $display("Results: %0d triangles (layers %0d, copies %0d, edge-on %0d, tiny %0d, slivers %0d; %0d with the depth test and a safe plane, %0d writing depths without the test)",
                 N, kinds_made[8] + kinds_made[9] + kinds_made[10] + kinds_made[11], kinds_made[12], kinds_made[13], kinds_made[6], kinds_made[0],
                 safe_made, lowering_made);
        $display("  the raster of before: %0d clocks, %0d of them walking; the new one: %0d clocks, %0d walking (%0d row ends, %0d jumps, of them %0d that only B made)",
                 done_old, walked_old, done_new, walked_new, skips, jumps, jumps_b);
        $display("  texture outputs %0d / %0d, depth writes %0d / %0d, colour writes %0d / %0d (before / new)",
                 nt_old, nt_new, nd_old, nd_new, nc_old, nc_new);
        $display("  wrong: texture outputs %0d, depth writes %0d, colour writes %0d; ring overrun %0d", wrong_t, wrong_d, wrong_c, too_far);
        $display("  walker copies different from its own bits: %0d clocks; far bounds checked %0d (%0d not 0), above a stored depth: %0d",
                 copy_wrong, bounds_checked, bounds_nonzero, bound_wrong);
        if (SPEED == 0) $display("  (SPEED = 0) clocks where an output is different: %0d of %0d", different_clocks, clocks);
        if (wrong_t == 0 && wrong_d == 0 && wrong_c == 0 && too_far == 0 && nt_old == nt_new && nd_old == nd_new && nc_old == nc_new
            && nt_old > 20000 && copy_wrong == 0 && bound_wrong == 0 && bounds_nonzero > 1000
            && (SPEED != 0 || (different_clocks == 0 && done_new == done_old))
            && (!SPEED[0] || skips + jumps > 10000) && (!SPEED[1] || jumps_b > 2000) && (SPEED == 0 || done_new < done_old))
            $display("PASSED: every check is right");
        else
            $display("FAILED");
        $finish;
    end

    // a watchdog
    initial begin
        #2_000_000_000;
        $display("FAILED: stuck at time %0d", $time);
        $finish;
    end

endmodule
