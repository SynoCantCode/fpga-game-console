// card_prep.v
// Gets one triangle ready for the raster, for ONE tile.
// The card (made by setup, stored in DDR3) describes the triangle for the whole screen: each fence's score at the
// screen's top-left pixel (0, 0) and how it changes per pixel right / down; the same for the camera distance; the
// triangle's box on the screen; its colour and switches.
// The raster wants the scores where IT starts walking, inside this tile. So:
//   1: cut the triangle's box down to this tile;  2: round to whole quads, the start pixel (X, Y)
//   3, 4: each score at (X, Y) = score at (0, 0) + X x (change per pixel right) + Y x (change per pixel down)
//         (4 values x 2 multiplies = the 8 multiplies, done once per triangle per tile)
// "empty" = the box doesn't reach into this tile at all (nothing to draw here).
//   5, 6, 7: 2x ANTI-ALIASING (2026-11-12; was 4x): each pixel is tested at 2 SAMPLE points, in 1/16 pixel from its
//         centre: (-4, -4) and (4, 4) (a diagonal: the standard 2x pattern). The raster handles a quad (2 x 2 pixels)
//         at a time, so 8 SLOTS: slot = pixel x 2 + sample (pixel 0 = top-left of the quad, 1 = top-right, 2 =
//         bottom-left, 3 = bottom-right). For each slot: how much each edge value and the depth differ from the quad's
//         top-left pixel centre. Fixed for the whole triangle, so worked out once here; the raster then only adds.
//         An edge's change per 1/16 pixel is a / 16 and b / 16 (a and b are multiples of 16: exact), so a sample's
//         edge offset = (a / 16) x dx + (b / 16) x dy = +-(a / 16 + b / 16) x 4: shifts and an add, no multiplier.
//         The depth: (za x dx + zb x dy + 8) / 16, rounded (the same rule as before).
//         Everything here is kept in plain vectors at FIXED positions (not lists): Gowin has merged register lists
//         into "register RAMs" and picked wrong bits (see docs/reference/REBUILD_PLAN.md).
//
// The card's slot A (the first 64 bytes = 512 bits), as setup will write it (a suggestion, easy to change):
//   fence k (k = 0, 1, 2), starting at bit k x 88:   score at (0, 0)  40 bits signed
//                                                    change per pixel right  24 bits signed
//                                                    change per pixel down   24 bits signed
//   bits 264 - 359: camera distance at (0, 0), change per pixel right, change per pixel down (32 bits each)
//   bits 360 - 423: the box on the screen, in pixels: left, right, top, bottom (16 bits each)
//                   (2026-11-19: the bottom is its 10 bits 408 - 417; bits 422 - 423 are the BLEND MODE: 0 = off,
//                   1 = NORMAL, 2 = ADDITIVE, 3 = DARKEN (blend.v); it goes to the raster as the switches do)
//   bits 424 - 455: colour (0xAARRGGBB)
//   bits 456 - 463: switches: 456 depth test, 457 depth write, 458 colour write, 460 - 463 which slots are used
//   bits 464 - 511: TEXTURES (2026-11-16; used when bit 462 is set): 464 - 471 the texture's slot, 472 - 476 the
//                   triangle's shift s, 477 "too steep", 478 - 511 the top 34 bits of the texture planes
// Slot B (bits 512 - 1023), SMOOTH SHADING (used when bit 461 is set; 2026-11-12, main's 43f21cc): colour channel h's
// plane (P = colour x q / 512: C at pixel (0, 0), A per pixel right, B per pixel down, 32 bits each) at bit
// 512 + h x 96 (C, then A, then B); h = 0 blue, 1 green, 2 red, 3 alpha. Card prep moves each to the raster's start
// pixel, as it does the depth (stations 3 - 4: 8 more multiplies). Plain vectors: channel h at [h x 32 +: 32].
// TEXTURES: the U and V planes (U = (u x q) >> s + 2^26: see setup.v), 162 bits = {V.B, V.A, V.C, U.B, U.A, U.C}, 27
// bits each, wrapping: the low 128 in slot B's bits 384 - 511 (card bits 896 - 1023), the top 34 in slot A's bits
// 478 - 511. Card prep moves U and V to the start pixel like the others (stations 3 - 4: 4 more multiplies).
//
// THE CARD IS NOT COPIED (2026-11-17). THE RULE: "card" must stay as it is from "start" until the raster has taken
// the triangle (the outputs are only good while it does). The controller's prep_card register does exactly that: it
// changes only when the sender takes the next card, after the raster took this one. Before, card prep kept its own
// copy of everything it used from the card (about 960 flip-flops holding what prep_card already holds); now the
// steps, the colour, the switches and the texture numbers go to the raster straight from the card, and the stations
// read the card itself.
// ONE MULTIPLIER PER VALUE, USED TWICE (2026-11-17): a value at the start pixel needs 2 multiplies (step right x
// start x, step down x start y). They were done on the same clock by 2 multipliers each (20 DSP blocks, each working
// 1 clock in the 8 a card takes); now each value's one multiplier does them on 2 clocks in a row (10 DSP blocks), and
// the value is added up in 2 steps. It is ready a clock later than before, still 3 clocks before "done".
// (One card at a time, as always: "start" only after the last card's "done".)
// The slots (same day): slot 0 and 1 (the quad's top-left pixel) are the sample offsets themselves, so they are the
// registers that already hold those (no second copy); the other 6 slots have registers.
// THE RASTER'S SPEED-UPS (2026-11-21, raster.v: THE GROUP JUMP AND COARSE DEPTH): stations 5 - 8 also work out, beside
// the rest, the numbers the raster's walker needs to know a GROUP (4 quads) ahead whether anything can be drawn there:
//   g0 .. g2   each edge's REACH at the start quad: e + R, R = max(0, 6a) + max(0, a) + max(0, b) + |the samples'
//              offset| = the most the edge's value grows over the 4 quads from a quad, at any of their 8 slots
//   z_reach    z + M, M = 2 x max(0, 8 za) + max(0, 6 za) + max(0, za) + max(0, zb) + the bigger sample offset: the
//              most the depth grows over the group the walker reaches TWO moves on (1 or 4 quads each; 2026-11-21
//              final: the raster compares a clock before it decides)
//   z_safe     1 when z +- (128 |za| + 32 |zb| + 1) stays inside 0 .. 2^32 - 1: then no depth the raster works out in
//              this tile wraps around, and z_reach (stepped along) is a true upper bound
// Shifts, adds and picks only (no multiplies), each station one add deep; done comes at the same clock as before.

module card_prep (
    input wire clk,
    input wire start,                       //1 for one clock: prepare this card for this tile
    input wire [1023:0] card,               //slot A (bits 0 - 511), slot B (512 - 1023: smooth colour planes)
                                            //  HELD STILL from start until the raster has taken the triangle
    input wire [4:0] tile_x,                //which tile: 0 .. 19 across
    input wire [4:0] tile_y,                //            0 .. 22 down
    output reg done,                        //1 for one clock: the outputs below are ready (and stay until the next start)
    output reg empty,                       //1 = nothing of this triangle in this tile

    //===== For the raster =====
    output reg [4:0] box_qx0, box_qx1, box_qy0, box_qy1,
    output reg signed [39:0] e0, e1, e2,
    output wire signed [39:0] a0, a1, a2, b0, b1, b2,
    output reg [31:0] z,
    output wire signed [31:0] za, zb,
    output wire [31:0] colour,
    output wire depth_test, depth_write, colour_write,
    output wire [1:0] blend,                //(transparency, 2026-11-19) the card's blend mode
    //===== 2x anti-aliasing: each slot's offsets from the quad's top-left pixel centre (slot t = pixel x 2 + sample)
    output wire [3*8*28-1:0] slot_edge,     //edge k, slot t at bits (k x 8 + t) x 28: 28-bit signed
    output wire [8*32-1:0] slot_depth,      //slot t at bits t x 32 (wraps around at 32 bits, like the depths)
    //===== Smooth shading: the 4 colour planes at the start pixel (channel h at h x 32), their steps; 1 = smooth =====
    output wire smooth,
    output wire fogged,                     //the card's bit 459: fog this triangle
    output reg [127:0] colour_p,            //each channel's P at the start pixel (wraps around at 32 bits)
    output wire [127:0] colour_pa, colour_pb,   //each channel's change per pixel right / down
    //===== Textures: the U and V planes at the start pixel (27 bits, wrapping; still + 2^26), their steps =====
    output wire textured,                   //the card's bit 462
    output wire [7:0] texture_slot,         //which texture
    output wire [4:0] texture_shift,        //the triangle's shift s
    output wire texture_steep,              //"too steep": use the smallest mipmap
    output reg [26:0] tex_u, tex_v,
    output wire signed [26:0] tex_ua, tex_ub, tex_va, tex_vb,    //U's and V's change per pixel right / down
    //===== The raster's speed-ups (2026-11-21): the group jump's and coarse depth's numbers (see the top) =====
    output reg signed [39:0] g0, g1, g2,    //each edge's reach at the start quad (e + R)
    output reg [31:0] z_reach,              //z + M (wraps around at 32 bits like z)
    output reg z_safe,                      //1 = no depth in this tile wraps around
    output reg [161:0] tex_lane,            //(2026-11-21 final) the raster's texture lane's per-triangle numbers, ready-made:
                                            //  for U at [0 +: 81], V at [81 +: 81]: A + B (27 bits, wrapping), q = (A + B) / 4
                                            //  (rounded down) and -q, each 27 bits ({-q, q, A + B})
    output reg [4:0] first_bits             //(2026-11-21 final) the walker's first-quad bits, ready-made in registers (the
                                            //  raster takes them as they are: a register at the part boundary):
                                            //  [2:0] edge k's a > 0; [3] the box's first quad starts a group (qx0 a
                                            //  multiple of 4); [4] the row has quads after that group (qx0 + 3 < qx1)
);

//The sample points, in 1/16 pixel from the pixel's centre: sample 0 = (-4, -4), sample 1 = (4, 4)

//===== The card's pieces =====
wire signed [39:0] card_c0 = card[39:0],      card_c1 = card[127:88],    card_c2 = card[215:176];
wire signed [23:0] card_a0 = card[63:40],     card_a1 = card[151:128],   card_a2 = card[239:216];
wire signed [23:0] card_b0 = card[87:64],     card_b1 = card[175:152],   card_b2 = card[263:240];
wire [31:0] card_z0 = card[295:264];
wire signed [31:0] card_za = card[327:296], card_zb = card[359:328];
wire [15:0] card_left = card[375:360], card_right = card[391:376], card_top = card[407:392], card_bottom = {6'd0, card[417:408]};
wire [161:0] card_texture_planes = {card[511:478], card[1023:896]};      //{V.B, V.A, V.C, U.B, U.A, U.C}

//===== The box inside this tile =====
//The tile's own pixels: x from tile_x x 64 to + 63, y from tile_y x 32 to + 31 (tiles are 64 x 32)
wire [15:0] tile_left   = {5'd0, tile_x, 6'd0};
wire [15:0] tile_right  = {5'd0, tile_x, 6'd63};
wire [15:0] tile_top    = {6'd0, tile_y, 5'd0};
wire [15:0] tile_bottom = {6'd0, tile_y, 5'd31};

//The overlap of the triangle's box and the tile (the bigger of the two lefts, the smaller of the two rights, ...)
wire [15:0] left   = (card_left > tile_left)       ? card_left   : tile_left;
wire [15:0] right  = (card_right < tile_right)     ? card_right  : tile_right;
wire [15:0] top    = (card_top > tile_top)         ? card_top    : tile_top;
wire [15:0] bottom = (card_bottom < tile_bottom)   ? card_bottom : tile_bottom;

//The stations, each short (they read the card itself: it is held still, see THE RULE above):
//  1 TRIM      the overlap of the box and the tile (4 compares)
//  2 DECIDE    empty?; the quads; the start pixel
//  3 MULTIPLY  each value's step right x start x                    } the same multiplier,
//  4 MULTIPLY  each value's step down x start y;                    } on 2 clocks in a row
//       ADD    the value at (0, 0) + the first product
//  5    ADD    + the second product = the value at the start pixel  (alongside station 5 SAMPLE below)
//The card's pieces under the names the stations use (wires, not registers)
wire signed [39:0] c0 = card_c0, c1 = card_c1, c2 = card_c2;
wire signed [23:0] s_a0 = card_a0, s_a1 = card_a1, s_a2 = card_a2, s_b0 = card_b0, s_b1 = card_b1, s_b2 = card_b2;
wire [31:0] z0 = card_z0;
wire signed [31:0] s_za = card_za, s_zb = card_zb;
//smooth shading: the colour planes, channel h at [h x 32]: each channel's C (its value at pixel (0, 0)), A and B
wire [127:0] s_cc = {card[512 + 3 * 96 +: 32],      card[512 + 2 * 96 +: 32],      card[512 + 1 * 96 +: 32],      card[512 +: 32]};
wire [127:0] s_ca = {card[512 + 3 * 96 + 32 +: 32], card[512 + 2 * 96 + 32 +: 32], card[512 + 1 * 96 + 32 +: 32], card[512 + 32 +: 32]};
wire [127:0] s_cb = {card[512 + 3 * 96 + 64 +: 32], card[512 + 2 * 96 + 64 +: 32], card[512 + 1 * 96 + 64 +: 32], card[512 + 64 +: 32]};
//textures: U's and V's C (the value at pixel (0, 0)), A and B
wire [26:0] s_uc = card_texture_planes[26:0],  s_vc = card_texture_planes[107:81];
wire signed [26:0] s_ua = card_texture_planes[53:27],    s_ub = card_texture_planes[80:54];
wire signed [26:0] s_va = card_texture_planes[134:108],  s_vb = card_texture_planes[161:135];

reg [15:0] t_left, t_right, t_top, t_bottom;     //station 1: the trimmed box
reg [10:0] start_x;                              //station 2: the start pixel (top-left of the first quad)
reg [9:0] start_y;
//stations 3, 4: each value's product (first step right x start x, then step down x start y). Only as wide as what
//is used of it: an edge's a x start x is 24 x 12 bits = 36; the depth's, the colours' and the textures' sums wrap
//around at 32 / 27 bits, so only that many of their products' low bits are kept (2026-11-17: they were 64 / 39 bits)
reg signed [35:0] m_e0, m_e1, m_e2;
reg [31:0] m_z;
reg [127:0] m_c;                                 //the colour planes': channel h at [h x 32]
reg [26:0] m_u, m_v;                             //the textures'
reg [6:0] going;                                 //which stations are working on a card
integer h;
//stations 5 - 7 (anti-aliasing), plain vectors: edge k's at [k x W +: W]
reg signed [3*28-1:0] p_e4;                       //station 5: per edge, (a / 16 + b / 16) x 4 (sample 1's offset; sample 0's is minus it)
reg signed [3*28-1:0] p_ab;                       //   per edge, a + b
reg signed [32:0] p_zab;                          //   za + zb
wire signed [35:0] p_z4 = {p_zab[32], p_zab, 2'b00};      //   (za + zb) x 4 (sample 1's depth offset x 16)
reg signed [3*28-1:0] q_e0;                       //station 6: edge k, sample 0's offset = - p_e4 (sample 1's is p_e4 itself)
reg signed [2*32-1:0] q_z;                        //   sample s's depth change at [s x 32 +: 32], rounded
//station 7: the slots of the quad's other 3 pixels (pixel 1 = top-right, 2 = bottom-left, 3 = bottom-right)
reg [3*6*28-1:0] slot_edge_rest;                  //   edge k, pixel p (1 .. 3), sample s at [(k x 6 + (p - 1) x 2 + s) x 28 +: 28]
reg [6*32-1:0] slot_depth_rest;                   //   pixel p (1 .. 3), sample s at [((p - 1) x 2 + s) x 32 +: 32]
integer k, t;

wire signed [11:0] sx = $signed({1'b0, start_x});
wire signed [10:0] sy = $signed({1'b0, start_y});

//What the multipliers work on this clock: at station 4 (going[2]) the steps down and start y, otherwise the steps
//right and start x
wire down_turn = going[2];
wire signed [11:0] start_now = down_turn ? $signed({2'b00, start_y}) : sx;
wire signed [23:0] step_e0 = down_turn ? s_b0 : s_a0;
wire signed [23:0] step_e1 = down_turn ? s_b1 : s_a1;
wire signed [23:0] step_e2 = down_turn ? s_b2 : s_a2;
wire signed [31:0] step_z = down_turn ? s_zb : s_za;
wire [127:0] step_c = down_turn ? s_cb : s_ca;
wire signed [26:0] step_u = down_turn ? s_ub : s_ua;
wire signed [26:0] step_v = down_turn ? s_vb : s_va;

//WHAT EACH SUM STARTS FROM, AS NAMED WIRES THAT ARE KEPT (2026-11-17). The edges' scores and the texture's u, v are
//added up in 2 steps: at station 4 the value at (0, 0) + the first product, at station 5 that sum + the second.
//Written inside the sum ("e0 <= (going[2] ? c0 : e0) + m_e0"), Gowin built each of the five as ONE DSP block in its
//"add up" mode (MULTALU27X18, its ACCSEL input = going[2]) and LEFT OUT the value at (0, 0): the block's C input was
//tied to 0, so the chip worked out 0 + the two products. Every edge score was wrong (the cube test on the board: the
//clear colour nearly everywhere), while the plain Verilog was right in every test. Found by card_prep_equal_tb
//(tools/part_netlist_check.py: the Verilog and Gowin's netlist side by side): 209,981 of 209,988 clocks different.
//With the choice made on a kept wire OUTSIDE the block, Gowin builds "C + product" with C = that wire (still the
//same 10 DSP blocks) and the netlist equals the Verilog: 0 clocks different. The depth and the colours (32-bit
//products, MULT27X36 with the adder in logic) were never affected.
wire signed [39:0] e0_from /* synthesis syn_keep = 1 */;
wire signed [39:0] e1_from /* synthesis syn_keep = 1 */;
wire signed [39:0] e2_from /* synthesis syn_keep = 1 */;
wire [26:0] u_from /* synthesis syn_keep = 1 */;
wire [26:0] v_from /* synthesis syn_keep = 1 */;
assign e0_from = going[2] ? c0 : e0;
assign e1_from = going[2] ? c1 : e1;
assign e2_from = going[2] ? c2 : e2;
assign u_from = going[2] ? s_uc : tex_u;
assign v_from = going[2] ? s_vc : tex_v;

always @(posedge clk) begin
    going <= {going[5:0], start};
    done <= going[6];

    //----- station 1: TRIM -----
    if (start) begin
        t_left <= left;  t_right <= right;  t_top <= top;  t_bottom <= bottom;
    end

    //----- station 2: DECIDE -----
    if (going[0]) begin
        empty <= (t_left > t_right) || (t_top > t_bottom);
        //quads inside the tile: pixel x 0..63 -> quad 0..31, y 0..31 -> quad 0..15 (drop the lowest bit). Tiles
        //start at multiples of 64 across and 32 down, so a pixel's place inside its tile is its lowest 6 / 5 bits
        box_qx0 <= t_left[5:1];             box_qx1 <= t_right[5:1];
        box_qy0 <= {1'b0, t_top[4:1]};      box_qy1 <= {1'b0, t_bottom[4:1]};
        start_x <= {t_left[10:1], 1'b0};        //rounded down to the quad's left pixel (an even x)
        start_y <= {t_top[9:1], 1'b0};
    end

    //----- stations 3 and 4: MULTIPLY (step right x start x, then step down x start y) -----
    if (going[1] || going[2]) begin
        m_e0 <= step_e0 * start_now;  m_e1 <= step_e1 * start_now;  m_e2 <= step_e2 * start_now;
        m_z <= step_z * start_now;                                      //(the low 32 bits of the product)
        for (h = 0; h < 4; h = h + 1)
            m_c[h * 32 +: 32] <= $signed(step_c[h * 32 +: 32]) * start_now;
        m_u <= step_u * start_now;
        m_v <= step_v * start_now;
    end

    //----- stations 4 and 5: ADD (the value at (0, 0) + the first product, then + the second) -----
    if (going[2] || going[3]) begin
        e0 <= e0_from + m_e0;
        e1 <= e1_from + m_e1;
        e2 <= e2_from + m_e2;
        z  <= (going[2] ? z0 : z) + m_z;        //wraps around at 32 bits, the same way the raster's steps do
        for (h = 0; h < 4; h = h + 1)
            colour_p[h * 32 +: 32] <= (going[2] ? s_cc[h * 32 +: 32] : colour_p[h * 32 +: 32]) + m_c[h * 32 +: 32];
        tex_u <= u_from + m_u;                  //wraps around at 27 bits, the same way the raster's steps do
        tex_v <= v_from + m_v;
    end

    //----- station 5: SAMPLE (shifts and adds only) -----
    if (going[3]) begin
        for (k = 0; k < 3; k = k + 1) begin
            p_e4[k * 28 +: 28] <= ((edge_a(k) >>> 4) + (edge_b(k) >>> 4)) <<< 2;
            p_ab[k * 28 +: 28] <= edge_a(k) + edge_b(k);
        end
        p_zab <= s_za + s_zb;                   //(33 bits: nothing lost; p_z4 is this x 4)
    end

    //----- station 6: SUM: the change from the pixel's centre to each sample -----
    if (going[4]) begin
        for (k = 0; k < 3; k = k + 1)
            q_e0[k * 28 +: 28] <= -$signed(p_e4[k * 28 +: 28]);              //sample 0: (-4, -4)  (sample 1, (4, 4): p_e4)
        q_z[0 * 32 +: 32] <= (-p_z4 + 36'sd8) >>> 4;      //(+ 8: rounds to the nearest when dividing by 16)
        q_z[1 * 32 +: 32] <= ( p_z4 + 36'sd8) >>> 4;
    end

    //----- station 7: SLOT: + the pixel's place in the quad (+a, +b, +a+b; the top-left pixel's + 0 needs no register) -----
    if (going[5]) begin
        for (k = 0; k < 3; k = k + 1)
            for (t = 0; t < 2; t = t + 1) begin
                slot_edge_rest[(k * 6 + 0 * 2 + t) * 28 +: 28] <= sample_edge(k, t) + edge_a(k);
                slot_edge_rest[(k * 6 + 1 * 2 + t) * 28 +: 28] <= sample_edge(k, t) + edge_b(k);
                slot_edge_rest[(k * 6 + 2 * 2 + t) * 28 +: 28] <= sample_edge(k, t) + $signed(p_ab[k * 28 +: 28]);
            end
        for (t = 0; t < 2; t = t + 1) begin
            slot_depth_rest[(0 * 2 + t) * 32 +: 32] <= q_z[t * 32 +: 32] + s_za;
            slot_depth_rest[(1 * 2 + t) * 32 +: 32] <= q_z[t * 32 +: 32] + s_zb;
            slot_depth_rest[(2 * 2 + t) * 32 +: 32] <= q_z[t * 32 +: 32] + p_zab[31:0];
        end
    end
end

//===== THE SPEED-UPS' NUMBERS (2026-11-21): stations 5 - 8, beside the others (see the top) =====
//(final, 2026-11-21: station 5 only CATCHES the card's numbers (max(0, x) is a pick: no add after the long wire from
// the controller's card register: build FIN_r2rep had prep_card -> zr_ab at -3.0 ns); the adds come at 6 - 8)
//per edge (edge k at [k x W +: W])
reg [3*24-1:0] r_apos, r_bpos;                    //station 5: max(0, a), max(0, b)
reg signed [3*28-1:0] r_grow;                     //station 6: 6 max(0, a)
reg signed [3*28-1:0] r_ab;                       //   max(0, a) + max(0, b)
reg signed [3*28-1:0] r_side;                     //   |the samples' offset| (|p_e4|)
reg signed [3*30-1:0] r_reach;                    //station 7: R (the three added)
//the depth (40 bits: nothing is lost)
wire signed [39:0] za40 = s_za, zb40 = s_zb;
reg signed [39:0] zr_apos, zr_bpos, zr_a, zr_b;   //station 5: max(0, za), max(0, zb), za, zb
reg signed [39:0] zr_grow;                        //station 6: 24 max(0, za)
reg signed [39:0] zr_ab;                          //   max(0, zb) - max(0, za)  (so 24 - 1 = 23 max(0, za) in all)
reg [39:0] zr_abs_a, zr_abs_b;                    //   |za|, |zb|
//(2026-12-05, fix V) the two sizes as "every bit turned over if negative, then + the sign bit", each step on a kept
//wire: an adder with two real numbers. As "(x < 0) ? -x : x" Gowin built the negate without adder cells: 10 steps in a
//row in the synthesized design (tools/logic_depth.py). The same 40 bits: test/abs_flip_equal_tb.v.
wire [39:0] zr_flip_a /* synthesis syn_keep = 1 */;
wire [39:0] zr_flip_b /* synthesis syn_keep = 1 */;
wire [39:0] zr_size_a /* synthesis syn_keep = 1 */;
wire [39:0] zr_size_b /* synthesis syn_keep = 1 */;
assign zr_flip_a = zr_a ^ {40{zr_a[39]}};
assign zr_flip_b = zr_b ^ {40{zr_b[39]}};
assign zr_size_a = zr_flip_a + {39'd0, zr_a[39]};
assign zr_size_b = zr_flip_b + {39'd0, zr_b[39]};
reg signed [39:0] zr_more;                        //station 7: M (+ the bigger of the 2 sample offsets)
reg [39:0] zr_span;                               //   128 |za| + 32 |zb| + 1: the most z moves from the start in the tile
//the texture lane (FIN3: the raster worked these out in front of its lane's adds: step_ub -> ln_us, 16.8 ns)
reg signed [26:0] t_ua, t_ub, t_va, t_vb;         //station 5: the card's steps caught
reg signed [27:0] t_both_u, t_both_v;             //station 6: A + B
always @(posedge clk) begin
    //----- station 5 (with SAMPLE): the card's numbers caught -----
    if (going[3]) begin
        for (k = 0; k < 3; k = k + 1) begin
            r_apos[k * 24 +: 24] <= (edge_a(k) > 28'sd0) ? edge_a(k) : 24'd0;
            r_bpos[k * 24 +: 24] <= (edge_b(k) > 28'sd0) ? edge_b(k) : 24'd0;
        end
        zr_apos <= (za40 > 40'sd0) ? za40 : 40'sd0;
        zr_bpos <= (zb40 > 40'sd0) ? zb40 : 40'sd0;
        zr_a <= za40;  zr_b <= zb40;
        t_ua <= s_ua;  t_ub <= s_ub;  t_va <= s_va;  t_vb <= s_vb;
    end
    //----- station 6 (with SUM) -----
    if (going[4]) begin
        for (k = 0; k < 3; k = k + 1) begin
            r_grow[k * 28 +: 28] <= ($signed({4'd0, r_apos[k * 24 +: 24]}) <<< 2) + ($signed({4'd0, r_apos[k * 24 +: 24]}) <<< 1);
            r_ab[k * 28 +: 28] <= $signed({4'd0, r_apos[k * 24 +: 24]}) + $signed({4'd0, r_bpos[k * 24 +: 24]});
            //(2026-12-04, timing) |p_e4| as "every bit turned over when negative, + 1 when negative": the same number,
            //written so it fits the carry chain (as "negative ? -x : x" it was 10 gates in a row, build H7_r2)
            r_side[k * 28 +: 28] <= (p_e4[k * 28 +: 28] ^ {28{p_e4[k * 28 + 27]}}) + {27'd0, p_e4[k * 28 + 27]};
        end
        zr_grow <= (zr_apos <<< 4) + (zr_apos <<< 3);
        zr_ab <= zr_bpos - zr_apos;
        zr_abs_a <= zr_size_a;                    //= (zr_a < 0) ? -zr_a : zr_a
        zr_abs_b <= zr_size_b;
        t_both_u <= t_ua + t_ub;  t_both_v <= t_va + t_vb;
    end
    //----- station 7 (with SLOT) -----
    if (going[5]) begin
        for (k = 0; k < 3; k = k + 1)
            r_reach[k * 30 +: 30] <= $signed(r_grow[k * 28 +: 28]) + $signed(r_ab[k * 28 +: 28]) + $signed(r_side[k * 28 +: 28]);
        //the bigger sample offset: sample 1's when za + zb >= 0, sample 0's when it is below
        zr_more <= zr_grow + zr_ab + (p_zab[32] ? $signed(q_z[0 * 32 +: 32]) : $signed(q_z[1 * 32 +: 32]));
        zr_span <= (zr_abs_a << 7) + (zr_abs_b << 5) + 40'd1;
        tex_lane <= {-{t_both_v[27], t_both_v[27:2]}, {t_both_v[27], t_both_v[27:2]}, t_both_v[26:0],
                     -{t_both_u[27], t_both_u[27:2]}, {t_both_u[27], t_both_u[27:2]}, t_both_u[26:0]};
    end
    //----- station 8 (the clock before "done") -----
    if (going[6]) begin
        g0 <= e0 + $signed(r_reach[0 * 30 +: 30]);
        g1 <= e1 + $signed(r_reach[1 * 30 +: 30]);
        g2 <= e2 + $signed(r_reach[2 * 30 +: 30]);
        z_reach <= z + zr_more[31:0];
        z_safe <= ({8'd0, z} >= zr_span) && ({8'd0, z} + zr_span < 40'h01_0000_0000);
        first_bits <= {({1'b0, box_qx0} + 6'd3 < {1'b0, box_qx1}), (box_qx0[1:0] == 2'd0),
                       (r_apos[2 * 24 +: 24] != 24'd0), (r_apos[1 * 24 +: 24] != 24'd0), (r_apos[0 * 24 +: 24] != 24'd0)};
    end
end

//edge k, sample t's offset from the pixel's centre (station 6's numbers)
function signed [27:0] sample_edge(input integer k, input integer t);
    sample_edge = (t == 0) ? q_e0[k * 28 +: 28] : p_e4[k * 28 +: 28];
endfunction

//The 8 slots of each edge: the top-left pixel's two are the sample offsets themselves; then the other 3 pixels' six
assign slot_edge = {slot_edge_rest[2 * 168 +: 168], p_e4[2 * 28 +: 28], q_e0[2 * 28 +: 28],
                    slot_edge_rest[1 * 168 +: 168], p_e4[1 * 28 +: 28], q_e0[1 * 28 +: 28],
                    slot_edge_rest[0 * 168 +: 168], p_e4[0 * 28 +: 28], q_e0[0 * 28 +: 28]};
assign slot_depth = {slot_depth_rest, q_z};

//===== Passed straight through =====
//(edge k's steps, for stations 5 - 7)
function signed [27:0] edge_a(input integer k);
    edge_a = (k == 0) ? s_a0 : (k == 1) ? s_a1 : s_a2;
endfunction
function signed [27:0] edge_b(input integer k);
    edge_b = (k == 0) ? s_b0 : (k == 1) ? s_b1 : s_b2;
endfunction

assign a0 = s_a0;  assign a1 = s_a1;  assign a2 = s_a2;      //(made 40 bits wide, keeping the sign)
assign b0 = s_b0;  assign b1 = s_b1;  assign b2 = s_b2;
assign za = s_za;  assign zb = s_zb;
assign colour = card[455:424];
assign smooth = card[461];                  //slot B used
assign colour_pa = s_ca;
assign colour_pb = s_cb;
assign textured = card[462];
assign texture_slot = card[471:464];
assign texture_shift = card[476:472];
assign texture_steep = card[477];
assign tex_ua = s_ua;  assign tex_ub = s_ub;
assign tex_va = s_va;  assign tex_vb = s_vb;
assign depth_test = card[456];
assign depth_write = card[457];
assign colour_write = card[458];
assign fogged = card[459];
assign blend = card[423:422];

endmodule
