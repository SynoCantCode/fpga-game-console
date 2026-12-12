// card_prep_reach_tb.v (2026-11-21, the raster speed-ups: raster.v, THE GROUP JUMP AND COARSE DEPTH)
// CARD PREP'S REACHES against the plain formulas, worked out here from card prep's own other outputs:
//   g_k      = e_k + max(0, 6 a_k) + max(0, a_k) + max(0, b_k) + |the samples' offset|, offset = (a_k / 16 + b_k / 16) x 4
//   z_reach  = z + max(0, 23 za) + max(0, zb) + the bigger of the 2 sample offsets of pixel 0 (slot_depth 0 and 1)
//   z_safe   = z >= S and z + S < 2^32, S = 128 |za| + 32 |zb| + 1
// The cards: 20,000 of random bits, each 32-bit word at a random size (as card_prep_equal_tb.v makes them: small and
// big numbers of both signs; a third with a depth plane like a real one's), for random tiles. (The cards mean nothing as triangles; the numbers must still be right.)
`timescale 1ns / 1ps

module card_prep_reach_tb;

    reg clk = 0;
    always #5 clk = ~clk;
    reg start = 0;
    reg [1023:0] card = 0;
    reg [4:0] tile_x = 0, tile_y = 0;
    wire done, empty;
    wire signed [39:0] e0, e1, e2, a0, a1, a2, b0, b1, b2, g0, g1, g2;
    wire [31:0] z, z_reach;
    wire signed [31:0] za, zb;
    wire [8*32-1:0] slot_depth;
    wire z_safe;
    wire [4:0] first_bits;
    wire [161:0] tex_lane;
    wire [26:0] tua, tub, tva, tvb;
    wire [4:0] box_qx0, box_qx1;

    card_prep prep (
        .clk(clk), .start(start), .card(card), .tile_x(tile_x), .tile_y(tile_y), .done(done), .empty(empty),
        .box_qx0(box_qx0), .box_qx1(box_qx1), .box_qy0(), .box_qy1(),
        .e0(e0), .e1(e1), .e2(e2), .a0(a0), .a1(a1), .a2(a2), .b0(b0), .b1(b1), .b2(b2),
        .z(z), .za(za), .zb(zb), .colour(), .depth_test(), .depth_write(), .colour_write(), .blend(),
        .slot_edge(), .slot_depth(slot_depth), .smooth(), .fogged(), .colour_p(), .colour_pa(), .colour_pb(),
        .textured(), .texture_slot(), .texture_shift(), .texture_steep(), .tex_u(), .tex_v(),
        .tex_ua(tua), .tex_ub(tub), .tex_va(tva), .tex_vb(tvb),
        .g0(g0), .g1(g1), .g2(g2), .z_reach(z_reach), .z_safe(z_safe), .first_bits(first_bits), .tex_lane(tex_lane));

    function signed [39:0] reach_of(input signed [39:0] ea, input signed [39:0] eb);
        reg signed [39:0] p;
        begin
            p = ((ea >>> 4) + (eb >>> 4)) <<< 2;
            reach_of = ((ea > 0) ? 6 * ea : 40'sd0) + ((ea > 0) ? ea : 40'sd0) + ((eb > 0) ? eb : 40'sd0) + ((p < 0) ? -p : p);
        end
    endfunction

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
    localparam N = 20000;
    integer wrong_first = 0;
    integer i, w, kind, wrong_g = 0, wrong_z = 0, wrong_safe = 0, safe_count = 0;
    reg [31:0] word;
    reg signed [39:0] want_g0, want_g1, want_g2;
    reg signed [63:0] m, span, za64, zb64;
    reg [31:0] want_z;
    reg want_safe;
    initial begin
        $display("card prep's reaches (the raster speed-ups) against the formulas: %0d random cards", N);
        repeat (10) @(posedge clk);             //(card prep's station bits start unknown: let them clear)
        for (i = 0; i < N; i = i + 1) begin
            #1;
            for (w = 0; w < 32; w = w + 1) begin
                word = $urandom;
                kind = $urandom % 8;
                if (kind == 0) word = 0;
                else if (kind < 4) word = word >> ($urandom % 32);
                else if (kind < 7) word = $signed(word) >>> ($urandom % 32);
                card[w * 32 +: 32] = word;
            end
            if ($urandom % 3 == 0) begin             //(a third: a depth plane like a real one's: mid-range, gentle steps)
                card[296 +: 32] = $signed($urandom % 4001) - 2000;
                card[328 +: 32] = $signed($urandom % 4001) - 2000;
                card[264 +: 32] = 32'h4000_0000 + $urandom % 32'h2000_0000;
            end
            tile_x = $urandom % 20;  tile_y = $urandom % 23;
            start = 1;
            @(posedge clk); #1;
            start = 0;
            while (done !== 1'b1) begin @(posedge clk); #1; end
            want_g0 = e0 + reach_of(a0, b0);  want_g1 = e1 + reach_of(a1, b1);  want_g2 = e2 + reach_of(a2, b2);
            za64 = za;  zb64 = zb;
            m = ((za64 > 0) ? 23 * za64 : 0) + ((zb64 > 0) ? zb64 : 0)
                + ((za64 + zb64 < 0) ? $signed(slot_depth[0 +: 32]) : $signed(slot_depth[32 +: 32]));
            want_z = z + m[31:0];
            span = 128 * ((za64 < 0) ? -za64 : za64) + 32 * ((zb64 < 0) ? -zb64 : zb64) + 1;
            want_safe = ({32'd0, z} >= span) && ({32'd0, z} + span < 64'h1_0000_0000);
            if (g0 !== want_g0 || g1 !== want_g1 || g2 !== want_g2) begin
                wrong_g = wrong_g + 1;
                if (wrong_g <= 5) $display("  WRONG reach, card %0d: %h %h %h, want %h %h %h (a0 %h b0 %h)", i, g0, g1, g2, want_g0, want_g1, want_g2, a0, b0);
            end
            if (z_reach !== want_z) begin
                wrong_z = wrong_z + 1;
                if (wrong_z <= 5) $display("  WRONG z_reach, card %0d: %h, want %h (z %h za %h zb %h)", i, z_reach, want_z, z, za, zb);
            end
            if (first_bits !== {({1'b0, box_qx0} + 6'd3 < {1'b0, box_qx1}), (box_qx0[1:0] == 2'd0), (a2 > 0), (a1 > 0), (a0 > 0)}) begin
                wrong_first = wrong_first + 1;
                if (wrong_first <= 5) $display("  WRONG first_bits, card %0d: %b (box %0d .. %0d, a %h %h %h)", i, first_bits, box_qx0, box_qx1, a0, a1, a2);
            end
            if (tex_lane !== {lane_of(tva, tvb), lane_of(tua, tub)}) begin
                wrong_first = wrong_first + 1;
                if (wrong_first <= 5) $display("  WRONG tex_lane, card %0d", i);
            end
            if (z_safe !== want_safe) begin
                wrong_safe = wrong_safe + 1;
                if (wrong_safe <= 5) $display("  WRONG z_safe, card %0d: %b, want %b (z %h za %h zb %h)", i, z_safe, want_safe, z, za, zb);
            end
            safe_count = safe_count + want_safe;
            repeat ($urandom % 4) @(posedge clk);
        end
        $display("Results: %0d cards; wrong reaches %0d, wrong z_reach %0d, wrong z_safe %0d, wrong first bits %0d (%0d cards safe)", N, wrong_g, wrong_z, wrong_safe, wrong_first, safe_count);
        if (wrong_g == 0 && wrong_z == 0 && wrong_safe == 0 && wrong_first == 0 && safe_count > 1000 && safe_count < N - 1000)
            $display("PASSED: every check is right");
        else
            $display("FAILED");
        $finish;
    end

endmodule
