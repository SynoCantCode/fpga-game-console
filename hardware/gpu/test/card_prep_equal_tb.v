// card_prep_equal_tb.v (2026-11-17)
// IS GOWIN'S NETLIST OF CARD_PREP THE SAME CIRCUIT AS THE VERILOG? The plain Verilog card_prep and Gowin's netlist of
// it (its modules renamed with "_net" at the end by tools/part_netlist_check.py) stand side by side, get exactly the
// same card and tile, and EVERY output is compared on EVERY clock (the box, the edges and their steps, the depth,
// the colour planes, the texture planes, the slots' offsets, done and empty; 2026-11-21: the speed-ups' reaches).
// Why: card_prep has 10 multipliers, each used on 2 clocks in a row (2026-11-17), and its only test reads the colour
// planes; on 2026-11-17 a build drew almost nothing on the board while every Verilog test passed.
// The stimulus: 20,000 cards of random bits, each 32-bit word of a card at a random size (all 32 bits, or shifted
// down with or without its sign, or 0: so small and big numbers of both signs meet in the multipliers), for random
// tiles; the next card right after "done" or a few clocks later. The cards mean nothing as triangles; the two
// circuits must still give the same answers.
// It runs only through tools/part_netlist_check.py (Verilator, two-state: every register starts at 0 in both).
`timescale 1ns / 1ps

module card_prep_equal_tb;

    reg clk = 0;
    always #5 clk = ~clk;

    reg start = 0;
    reg [1023:0] card = 0;
    reg [4:0] tile_x = 0, tile_y = 0;

    // every output of one card_prep in one row of bits (the bits' places are in CARD_PREP_PORTS below)
    localparam OUTS = 2400;
    wire [OUTS-1:0] a, b;                     // a = the Verilog, b = Gowin's netlist

`define CARD_PREP_PORTS(o) ( \
        .clk(clk), .start(start), .card(card), .tile_x(tile_x), .tile_y(tile_y), .done(o[0]), .empty(o[1]), \
        .box_qx0(o[2 +: 5]), .box_qx1(o[7 +: 5]), .box_qy0(o[12 +: 5]), .box_qy1(o[17 +: 5]), \
        .e0(o[22 +: 40]), .e1(o[62 +: 40]), .e2(o[102 +: 40]), \
        .a0(o[142 +: 40]), .a1(o[182 +: 40]), .a2(o[222 +: 40]), .b0(o[262 +: 40]), .b1(o[302 +: 40]), .b2(o[342 +: 40]), \
        .z(o[382 +: 32]), .za(o[414 +: 32]), .zb(o[446 +: 32]), .colour(o[478 +: 32]), \
        .depth_test(o[510]), .depth_write(o[511]), .colour_write(o[512]), \
        .slot_edge(o[513 +: 672]), .slot_depth(o[1185 +: 256]), .smooth(o[1441]), .fogged(o[1442]), \
        .colour_p(o[1443 +: 128]), .colour_pa(o[1571 +: 128]), .colour_pb(o[1699 +: 128]), \
        .textured(o[1827]), .texture_slot(o[1828 +: 8]), .texture_shift(o[1836 +: 5]), .texture_steep(o[1841]), \
        .tex_u(o[1842 +: 27]), .tex_v(o[1869 +: 27]), \
        .tex_ua(o[1896 +: 27]), .tex_ub(o[1923 +: 27]), .tex_va(o[1950 +: 27]), .tex_vb(o[1977 +: 27]), .blend(o[2004 +: 2]),         .g0(o[2006 +: 40]), .g1(o[2046 +: 40]), .g2(o[2086 +: 40]), .z_reach(o[2126 +: 32]), .z_safe(o[2158]), .first_bits(o[2159 +: 5]), .tex_lane(o[2164 +: 162]))

    card_prep verilog `CARD_PREP_PORTS(a);
    card_prep_net netlist `CARD_PREP_PORTS(b);
    assign a[OUTS-1:2326] = 0;                //(the row's unused top)
    assign b[OUTS-1:2326] = 0;

    function [8*14-1:0] name_of(input integer bit_at);
        name_of = (bit_at == 0) ? "done" : (bit_at == 1) ? "empty" : (bit_at < 22) ? "the box" : (bit_at < 142) ? "e0 e1 e2" :
                  (bit_at < 382) ? "a0..b2" : (bit_at < 414) ? "z" : (bit_at < 478) ? "za zb" : (bit_at < 510) ? "colour" :
                  (bit_at < 513) ? "switches" : (bit_at < 1185) ? "slot_edge" : (bit_at < 1441) ? "slot_depth" :
                  (bit_at < 1443) ? "smooth fogged" : (bit_at < 1571) ? "colour_p" : (bit_at < 1827) ? "colour_pa pb" :
                  (bit_at < 1842) ? "texture bits" : (bit_at < 1896) ? "tex_u tex_v" : (bit_at < 2006) ? "tex steps" :
                  (bit_at < 2126) ? "reaches g" : "z_reach z_safe";
    endfunction

    integer clocks = 0, different_clocks = 0, dones = 0, empties = 0, n, first_bit;
    always @(posedge clk) begin
        clocks = clocks + 1;
        if (a !== b) begin
            different_clocks = different_clocks + 1;
            if (different_clocks <= 8) begin
                first_bit = 0;
                for (n = OUTS - 1; n >= 0; n = n - 1) if (a[n] !== b[n]) first_bit = n;
                $display("  different at %0t (card %0d, done %b %b, empty %b %b), first at bit %0d (%0s):",
                         $time, i, a[0], b[0], a[1], b[1], first_bit, name_of(first_bit));
                $display("     Verilog e0 %h e1 %h e2 %h z %h tex_u %h colour_p %h", a[22 +: 40], a[62 +: 40], a[102 +: 40], a[382 +: 32], a[1842 +: 27], a[1443 +: 128]);
                $display("     netlist e0 %h e1 %h e2 %h z %h tex_u %h colour_p %h", b[22 +: 40], b[62 +: 40], b[102 +: 40], b[382 +: 32], b[1842 +: 27], b[1443 +: 128]);
            end
        end
        if (a[0]) begin dones = dones + 1;  empties = empties + a[1]; end
    end

    localparam N = 20000;
    integer i, w, kind, waited;
    reg [31:0] word;
    initial begin
        $display("card_prep, Verilog against Gowin's netlist: %0d random cards, every output on every clock", N);
        repeat (3) @(posedge clk);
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
            tile_x = $urandom % 20;  tile_y = $urandom % 23;
            start = 1;
            @(posedge clk); #1;
            start = 0;
            waited = 0;
            while (!a[0] && waited < 200) begin @(posedge clk); waited = waited + 1; end
            if (waited == 200) begin $display("  FAIL  card %0d: never done", i);  different_clocks = different_clocks + 1; end
            repeat ($urandom % 4) @(posedge clk);
        end
        repeat (20) @(posedge clk);
        $display("Results: %0d clocks compared, %0d cards done (%0d of them empty in their tile)", clocks, dones, empties);
        $display("  clocks where an output is different: %0d", different_clocks);
        if (different_clocks == 0 && dones == N && empties < N - 500)
            $display("PASSED: every check is right");
        else
            $display("FAILED");
        $finish;
    end

endmodule
