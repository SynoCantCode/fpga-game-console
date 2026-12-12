// texture_coords.v (textures step 5, 2026-11-16)
// For ONE QUAD of a textured triangle: where in the texture each of its 4 pixels lands (u, v), and which mipmap
// level to read. A new quad can go in every clock; its answer comes out 11 clocks later (T0 .. T9, T4 being two).
//
// WHAT COMES IN (the raster's walker and the card):
//   us, vs     the card's U and V planes at ONE SAMPLE POINT of the quad that is inside the triangle (slot "pick").
//              U = (u x q) >> s: the texture position u (1/256 texel) times q (the depth: bigger = closer), brought
//              down by the triangle's shared shift s to fit 27 bits. u x q is what changes evenly across the screen;
//              u itself doesn't (a floor's far texels are squeezed).
//              WHY A SAMPLE POINT AND NOT THE QUAD'S CENTRE: at a triangle's tip the quad's centre can lie outside
//              the triangle. There the plane's value can be past the end of its 27-bit field, and a 27-bit number
//              that passes its end wraps around to the other end: a texel from the far side of the texture on a
//              corner pixel. A point inside the triangle is always between the 3 corners' values (setup keeps 4,096
//              of room for the planes' rounding), so it never wraps. The step from that point to the centre is made
//              AFTER the multiply, in texels, where there is room (station T4).
//   pick       which slot's sample point us, vs are at (slot = pixel x 2 + sample; 0 if the quad draws nothing)
//   au, bu     how much U changes one pixel right / one pixel down (av, bv: the same for V)
//   za, zb     how much q changes one pixel right / down
//   r, p       1 / q from the colour lane's reciprocal unit: 1 / q = r / 2^(16 + p)
//   centre     1 = that 1 / q is the QUAD'S CENTRE's (the centre is inside the triangle: the raster's centre_inside);
//              0 = it is 1 / q AT THE SAMPLE POINT "pick" itself (see THE ANCHOR below)
//   s, steep   the card's shift and its "too steep" bit
//
// THE MATHS (docs/GPU_textures_plan.md; the same operations as test/texture/tex_quad.py, which the test compares
// with bit for bit):
//   u at the sample point      u_s = U x (1 / q)
//   the slope if q stood still a_u = A_U x (1 / q)             (b_u: the same, one pixel down)
//   u at the centre            u_c = u_s + (kx x a_u + ky x b_u) / 4       (kx, ky: from the sample point to the
//                              centre in quarter pixels: -3, -1, 1 or 3. Exact: U is a plane, and 1 / q is the centre's)
//   how fast q changes         g_x = za x (1 / q)                 (a fraction: q's change per pixel / q)
//   the true slope             du/dx = a_u - u_c x g_x            (and du/dy, dv/dx, dv/dy the same way)
//   each pixel                 u = u_c -+ du/dx / 2 -+ du/dy / 2  (the pixels' centres are half a pixel from the quad's)
// THE ANCHOR (2026-11-18). WHAT WAS WRONG: the step to the centre above is exact only with the CENTRE's 1 / q. But on
// a quad whose centre is outside the triangle the raster takes 1 / q at the sample point "pick" (a q outside the
// triangle can be far out of range). U at the centre x 1 / q of the sample point = u, v off by
// (u, v) x (q_centre / q_sample - 1): on a floor with v in the thousands, up to 103 texels (measured:
// test/texture/tex_seam_study.py; 316 with v near 8,000: tex_audit.py). Seen as a seam of odd pixels where two
// triangles of one textured surface meet, and a pale dotted outline on its outer edges.
// WHAT IS DONE NOW: with centre = 0 the step to the centre with the plane's slopes (T4) is NOT taken. u_s is exact AT
// THE SAMPLE POINT (U and 1 / q are both from there), so it stays there as the anchor: the true slopes are worked
// out there (T5, T6), and THEN the step to the centre is made with those true slopes (T7, T8: the same two small
// stations as T4a, T4b: x 3, x 1, x -1 or x -3 = an add and a sign; no multiplier): u_c = u_s + (kx x du/dx +
// ky x du/dy) / 4. The 4 pixels are reached from the centre as before (T9). With centre = 1 every bit is as before.
// (The first version of this, the same day, reached the 4 pixels straight from the sample point in one station
// (x 1, 2, 3 or 5 of each slope): 1,326 more logic cells and Gowin's estimate down from 105 to 94 MHz. This one
// uses the two stations where u, v only waited for the level.)
//   the level                  the longer of the two screen steps (length ~ max + min / 2), x 1.41, its top bit:
//                              = round(log2(texels per pixel)). The texture unit limits it to the texture's last level.
//
// THE STATIONS (one multiply or one shift or one add chain in each; the 12 multiplies are 27 x 18 bits or smaller:
// one DSP block each):
//   T0  the inputs, caught in registers
//   T1  6 multiplies: us, vs, au, bu, av, bv x r.   za, zb made narrow (27 bits).   How far to shift down
//   T2  the shift's first half (by 0, 8 .. 40).     2 multiplies: the narrow za, zb x r
//   T3  the shift's second half (by 0 .. 7) and the clamps: u_s, v_s, the 4 slopes; g_x, g_y
//   T4a the step to the quad's centre, across and down (x 3, x 1, x -1 or x -3: an add and a sign each)
//   T4b to the quad's centre: u_c, v_c = the sample point's + both steps (centre = 0: the sample point's, as they are)
//       (one station at first: Gowin's estimate was 77.8 MHz, 17 logic levels; the GPU's clock is 80)
//   T5  4 multiplies: u_c, v_c x g_x, g_y
//   T6  the 4 true slopes
//   T7  the two screen steps' lengths.              centre = 0: the step to the centre with the TRUE slopes (as T4a)
//   T8  the longer one, x 1.406.                    centre = 0: u_c, v_c = the sample point's + both steps (as T4b)
//   T9  its top bit = the level.                    The 4 pixels' u and v
//
// NUMBER FORMATS: u, v signed 22 bits in 1/256 texel (+-8,192 texels); slopes signed 24 bits in 1/4,096 texel
// (+-2,048 texels a pixel); g signed 18 bits, a fraction of 2^17. Anything bigger is clamped (only quads whose centre
// is outside the triangle, or triangles thinner than a pixel, get there).

module texture_coords (
    input wire clk,
    input wire signed [26:0] us, vs,
    input wire [2:0] pick,
    input wire signed [26:0] au, bu, av, bv,
    input wire signed [31:0] za, zb,
    input wire [16:0] r,
    input wire [5:0] p,                      //(0 .. 31: q is 32 bits)
    input wire centre,                       //1 = r is the quad's centre's; 0 = the sample point's (2026-11-18)
    input wire [4:0] s,
    input wire steep,
    input wire textured,                     //rides along: 1 = this quad's triangle has a texture
    input wire [7:0] slot,                   //rides along: which texture
    output reg [4*22-1:0] u,                 //pixel i's u at [i x 22] (0 top-left, 1 top-right, 2 bottom-left, 3 bottom-right)
    output reg [4*22-1:0] v,
    output reg [3:0] level,                  //0 .. 15 (15 if too steep)
    output reg textured_out,
    output reg [7:0] slot_out
);

//===== Clamps: a signed number into fewer bits (if the bits above don't all repeat the sign: the biggest / smallest) =====
function signed [21:0] clamp22(input signed [48:0] x);
    clamp22 = (x[48:21] == {28{x[48]}}) ? x[21:0] : {x[48], {21{!x[48]}}};
endfunction
function signed [23:0] clamp24(input signed [48:0] x);
    clamp24 = (x[48:23] == {26{x[48]}}) ? x[23:0] : {x[48], {23{!x[48]}}};
endfunction
function signed [26:0] clamp27(input signed [31:0] x);
    clamp27 = (x[31:26] == {6{x[31]}}) ? x[26:0] : {x[31], {26{!x[31]}}};
endfunction
function signed [17:0] clamp18(input signed [45:0] x);
    clamp18 = (x[45:17] == {29{x[45]}}) ? x[17:0] : {x[45], {17{!x[45]}}};
endfunction
//a slope's size (its bits turned over + 1 if negative): 0 .. 2^23
function [23:0] size_of(input signed [23:0] x);
    size_of = x[23] ? (~x + 24'd1) : x;
endfunction
//a screen step's length from its u part and v part: the bigger + half the smaller (within 12% of the true length)
function [24:0] length_of(input [23:0] a, input [23:0] b);
    length_of = (a > b) ? ({1'b0, a} + {2'b00, b[23:1]}) : ({1'b0, b} + {2'b00, a[23:1]});
endfunction
//where a number's top 1 bit is (0 for 0)
//(2026-12-05, fix R) WHERE THE HIGHEST 1 BIT IS (0 for 0), as a TREE: each 4 bits, then each 16, then all 64.
//The loop "for every bit: if it is 1, the answer is its number" gives the same answer, but Gowin builds it as a chain:
//11 - 12 steps in a row in the synthesized design (tools/logic_depth.py) where the tree is about 5, with fewer cells.
//The same function sits in every part that needs it; test/top_one_equal_tb.v compares each part's old loop with it.
function [5:0] top_one(input [63:0] v);
    reg [15:0] any4;                     //4 bits number i have a 1
    reg [31:0] place4;                   //where in them (2 bits each)
    reg [3:0] any16;                     //16 bits number g have a 1
    reg [15:0] place16;                  //where in them (4 bits each)
    reg [1:0] four, sixteen;
    integer i, g;
    begin
        for (i = 0; i < 16; i = i + 1) begin
            any4[i] = |v[4 * i +: 4];
            place4[2 * i +: 2] = v[4 * i + 3] ? 2'd3 : v[4 * i + 2] ? 2'd2 : v[4 * i + 1] ? 2'd1 : 2'd0;
        end
        for (g = 0; g < 4; g = g + 1) begin
            any16[g] = |any4[4 * g +: 4];
            four = any4[4 * g + 3] ? 2'd3 : any4[4 * g + 2] ? 2'd2 : any4[4 * g + 1] ? 2'd1 : 2'd0;
            place16[4 * g +: 4] = {four, place4[2 * (4 * g + four) +: 2]};
        end
        sixteen = any16[3] ? 2'd3 : any16[2] ? 2'd2 : any16[1] ? 2'd1 : 2'd0;
        top_one = {sixteen, place16[4 * sixteen +: 4]};
    end
endfunction
function [4:0] top_bit(input [25:0] x);
    reg [5:0] t;
    begin
        t = top_one({38'd0, x});
        top_bit = t[4:0];
    end
endfunction
//one pixel: the centre -+ half of each slope. The centre gets 5 more bits below (4: slopes are in 1/4,096; 1: the half)
function signed [21:0] pixel_of(input signed [21:0] centre_, input signed [23:0] dx, input signed [23:0] dy,
                                input right, input down_);
    reg signed [28:0] sum;
    begin
        sum = $signed({centre_, 5'd0}) + (right ? dx : -dx) + (down_ ? dy : -dy);
        pixel_of = clamp22(sum >>> 5);
    end
endfunction

//===== T0: the inputs =====
reg signed [26:0] t0_us, t0_vs, t0_au, t0_bu, t0_av, t0_bv;
reg [2:0] t0_pick;
reg signed [31:0] t0_za, t0_zb;
reg [16:0] t0_r;
reg [5:0] t0_p;
reg [4:0] t0_s;
reg t0_steep, t0_textured, t0_centre;
reg [7:0] t0_slot;
always @(posedge clk) begin
    t0_pick <= pick;
    t0_us <= us;  t0_vs <= vs;  t0_au <= au;  t0_bu <= bu;  t0_av <= av;  t0_bv <= bv;
    t0_za <= za;  t0_zb <= zb;
    t0_r <= r;  t0_p <= p;  t0_s <= s;
    t0_steep <= steep;  t0_textured <= textured;  t0_slot <= slot;  t0_centre <= centre;
end

//===== T1: x r (6 multiplies); q's steps made narrow; how far to shift =====
//(U x r) / 2^(16 + p - s) = u in 1/256 texel: "down" = 16 + p - s (0 .. 47; under 0 can't happen inside a triangle)
wire signed [17:0] t0_r_signed = {1'b0, t0_r};
wire signed [7:0] t0_down = $signed({2'b00, t0_p}) + 8'sd16 - $signed({3'b000, t0_s});
//q's steps: when q is big (p > 25) their lowest p - 25 bits are too small to matter: dropped, so 27 bits are enough
wire [2:0] t0_drop = (t0_p > 6'd25) ? (t0_p - 6'd25) : 3'd0;
reg signed [44:0] t1_us, t1_vs, t1_au, t1_bu, t1_av, t1_bv;
//(2026-12-05) every product in this part on a NAMED wire: its multiplier block then gets that name (t1_us_now_0_s ...)
//instead of a number that changes when the file does (console.cst pins all 12 by name: fix T moved 4 of the numbers)
wire signed [44:0] t1_us_now = t0_us * t0_r_signed, t1_vs_now = t0_vs * t0_r_signed;
wire signed [44:0] t1_au_now = t0_au * t0_r_signed, t1_bu_now = t0_bu * t0_r_signed;
wire signed [44:0] t1_av_now = t0_av * t0_r_signed, t1_bv_now = t0_bv * t0_r_signed;
reg [2:0] t1_pick;
reg signed [26:0] t1_za, t1_zb;
reg [16:0] t1_r;
reg [5:0] t1_down;
reg [4:0] t1_g_down;                     //g's shift: p, at most 25
reg t1_steep, t1_textured, t1_centre;
reg [7:0] t1_slot;
always @(posedge clk) begin
    t1_us <= t1_us_now;  t1_vs <= t1_vs_now;
    t1_pick <= t0_pick;
    t1_au <= t1_au_now;  t1_bu <= t1_bu_now;
    t1_av <= t1_av_now;  t1_bv <= t1_bv_now;
    t1_za <= clamp27(t0_za >>> t0_drop);
    t1_zb <= clamp27(t0_zb >>> t0_drop);
    t1_r <= t0_r;
    t1_down <= t0_down[7] ? 6'd0 : t0_down[5:0];
    t1_g_down <= (t0_p > 6'd25) ? 5'd25 : t0_p[4:0];
    t1_steep <= t0_steep;  t1_textured <= t0_textured;  t1_slot <= t0_slot;  t1_centre <= t0_centre;
end

//===== T2: the shift's first half (by 0, 8, 16 .. 40); the narrow za, zb x r (2 multiplies) =====
//(the slopes keep 4 more bits below the point than u, v: they go in moved up by 4)
wire [5:0] t1_coarse = {t1_down[5:3], 3'b000};
wire signed [17:0] t1_r_signed = {1'b0, t1_r};
reg signed [44:0] t2_us, t2_vs;
reg [2:0] t2_pick;
reg signed [48:0] t2_au, t2_bu, t2_av, t2_bv;
reg signed [44:0] t2_gx, t2_gy;
wire signed [44:0] t2_gx_now = t1_za * t1_r_signed, t2_gy_now = t1_zb * t1_r_signed;
reg [2:0] t2_fine;
reg [4:0] t2_g_down;
reg t2_steep, t2_textured, t2_centre;
reg [7:0] t2_slot;
always @(posedge clk) begin
    t2_us <= t1_us >>> t1_coarse;
    t2_vs <= t1_vs >>> t1_coarse;
    t2_pick <= t1_pick;
    t2_au <= $signed({t1_au, 4'd0}) >>> t1_coarse;
    t2_bu <= $signed({t1_bu, 4'd0}) >>> t1_coarse;
    t2_av <= $signed({t1_av, 4'd0}) >>> t1_coarse;
    t2_bv <= $signed({t1_bv, 4'd0}) >>> t1_coarse;
    t2_gx <= t2_gx_now;
    t2_gy <= t2_gy_now;
    t2_fine <= t1_down[2:0];
    t2_g_down <= t1_g_down;
    t2_steep <= t1_steep;  t2_textured <= t1_textured;  t2_slot <= t1_slot;  t2_centre <= t1_centre;
end

//===== T3: the shift's second half (by 0 .. 7) and the clamps; g =====
//g = 2^17 x za / q = (narrow za x r x 2) / 2^(p, at most 25)
wire signed [48:0] t2_us_moved = t2_us >>> t2_fine;
wire signed [48:0] t2_vs_moved = t2_vs >>> t2_fine;
wire signed [48:0] t2_au_moved = t2_au >>> t2_fine;
wire signed [48:0] t2_bu_moved = t2_bu >>> t2_fine;
wire signed [48:0] t2_av_moved = t2_av >>> t2_fine;
wire signed [48:0] t2_bv_moved = t2_bv >>> t2_fine;
wire signed [45:0] t2_gx_moved = $signed({t2_gx, 1'b0}) >>> t2_g_down;
wire signed [45:0] t2_gy_moved = $signed({t2_gy, 1'b0}) >>> t2_g_down;
reg signed [21:0] t3_us, t3_vs;          //u, v at the sample point, 1/256 texel
reg [2:0] t3_pick;
reg signed [23:0] t3_au, t3_bu, t3_av, t3_bv;    //the slopes if q stood still, 1/4,096 texel
reg signed [17:0] t3_gx, t3_gy;
reg t3_steep, t3_textured, t3_centre;
reg [7:0] t3_slot;
always @(posedge clk) begin
    t3_us <= clamp22(t2_us_moved);  t3_vs <= clamp22(t2_vs_moved);
    t3_pick <= t2_pick;
    t3_au <= clamp24(t2_au_moved);  t3_bu <= clamp24(t2_bu_moved);
    t3_av <= clamp24(t2_av_moved);  t3_bv <= clamp24(t2_bv_moved);
    t3_gx <= clamp18(t2_gx_moved);  t3_gy <= clamp18(t2_gy_moved);
    t3_steep <= t2_steep;  t3_textured <= t2_textured;  t3_slot <= t2_slot;  t3_centre <= t2_centre;
end

//===== T4: from the sample point to the quad's centre =====
//Slot t = pixel x 2 + sample. Pixel 0 is the quad's top-left, 1 top-right, 2 bottom-left, 3 bottom-right; sample 0 is
//a quarter pixel up and left of its pixel's centre, sample 1 a quarter down and right. The quad's centre is half a
//pixel right and down of pixel 0's centre. So from the sample point to the centre, in quarter pixels:
//   across: a left pixel's sample 0: +3, its sample 1: +1;  a right pixel's sample 0: -1, its sample 1: -3
//   down:   the same with top / bottom
//(a slope is in 1/4,096 texel a pixel: x quarter pixels / 4 / 16 = 1/256 texel)
function signed [26:0] quarters(input signed [23:0] slope, input far_side, input second_sample);
    //near side (left / top): x 3 or x 1; far side (right / bottom): x -1 or x -3
    reg signed [26:0] once, three;
    begin
        once = slope;
        three = once + (once <<< 1);
        case ({far_side, second_sample})
            2'b00: quarters = three;
            2'b01: quarters = once;
            2'b10: quarters = -once;
            default: quarters = -three;
        endcase
    end
endfunction
function signed [21:0] to_centre(input signed [21:0] at_sample, input signed [26:0] across, input signed [26:0] down_);
    reg signed [27:0] step;
    begin
        step = across + down_;
        to_centre = clamp22(at_sample + (step >>> 6));
    end
endfunction
//----- T4a: the two steps, in quarter pixels x the slopes -----
//(fix T) the quarter steps: from quarter_step, one adder each (the 8 of them are at the end of this part)
wire signed [26:0] t3_q_ux, t3_q_uy, t3_q_vx, t3_q_vy, t6_q_ux, t6_q_uy, t6_q_vx, t6_q_vy;
reg signed [26:0] ta_ux, ta_uy, ta_vx, ta_vy;
reg signed [21:0] ta_us, ta_vs;
reg signed [23:0] ta_au, ta_bu, ta_av, ta_bv;
reg signed [17:0] ta_gx, ta_gy;
reg ta_steep, ta_textured, ta_centre;
reg [2:0] ta_pick;                       //(the sample point and "centre" ride on to T6: the anchor, 2026-11-18)
reg [7:0] ta_slot;
always @(posedge clk) begin
    ta_ux <= t3_q_ux;  ta_uy <= t3_q_uy;       //= quarters(t3_au, t3_pick[1], t3_pick[0]) ... (fix T: quarter_step, below)
    ta_vx <= t3_q_vx;  ta_vy <= t3_q_vy;
    ta_us <= t3_us;  ta_vs <= t3_vs;
    ta_au <= t3_au;  ta_bu <= t3_bu;  ta_av <= t3_av;  ta_bv <= t3_bv;
    ta_gx <= t3_gx;  ta_gy <= t3_gy;
    ta_steep <= t3_steep;  ta_textured <= t3_textured;  ta_slot <= t3_slot;  ta_centre <= t3_centre;  ta_pick <= t3_pick;
end
//----- T4b: the centre; or, when 1 / q is the sample point's, the sample point itself (the anchor, 2026-11-18) -----
reg signed [21:0] t4_uc, t4_vc;          //u, v at the anchor (the quad's centre or the sample point), 1/256 texel
reg signed [23:0] t4_au, t4_bu, t4_av, t4_bv;
reg signed [17:0] t4_gx, t4_gy;
reg t4_steep, t4_textured, t4_centre;
reg [2:0] t4_pick;
reg [7:0] t4_slot;
always @(posedge clk) begin
    t4_uc <= ta_centre ? to_centre(ta_us, ta_ux, ta_uy) : ta_us;
    t4_vc <= ta_centre ? to_centre(ta_vs, ta_vx, ta_vy) : ta_vs;
    t4_au <= ta_au;  t4_bu <= ta_bu;  t4_av <= ta_av;  t4_bv <= ta_bv;
    t4_gx <= ta_gx;  t4_gy <= ta_gy;
    t4_steep <= ta_steep;  t4_textured <= ta_textured;  t4_slot <= ta_slot;  t4_centre <= ta_centre;  t4_pick <= ta_pick;
end

//===== T5: u_c, v_c x g_x, g_y (4 multiplies) =====
reg signed [39:0] t5_ugx, t5_ugy, t5_vgx, t5_vgy;
wire signed [39:0] t5_ugx_now = t4_uc * t4_gx, t5_ugy_now = t4_uc * t4_gy;
wire signed [39:0] t5_vgx_now = t4_vc * t4_gx, t5_vgy_now = t4_vc * t4_gy;
reg signed [21:0] t5_uc, t5_vc;
reg signed [23:0] t5_au, t5_bu, t5_av, t5_bv;
reg t5_steep, t5_textured, t5_centre;
reg [2:0] t5_pick;
reg [7:0] t5_slot;
always @(posedge clk) begin
    t5_ugx <= t5_ugx_now;  t5_ugy <= t5_ugy_now;
    t5_vgx <= t5_vgx_now;  t5_vgy <= t5_vgy_now;
    t5_uc <= t4_uc;  t5_vc <= t4_vc;
    t5_au <= t4_au;  t5_bu <= t4_bu;  t5_av <= t4_av;  t5_bv <= t4_bv;
    t5_steep <= t4_steep;  t5_textured <= t4_textured;  t5_slot <= t4_slot;  t5_centre <= t4_centre;  t5_pick <= t4_pick;
end

//===== T6: the true slopes: du/dx = a_u - u_c x g_x (the product is in 1/256 x 1/2^17: / 2^13 = 1/4,096 texel) =====
function signed [23:0] true_slope(input signed [23:0] still, input signed [39:0] product);
    reg signed [48:0] difference;
    begin
        difference = still - (product >>> 13);
        true_slope = clamp24(difference);
    end
endfunction
reg signed [23:0] t6_dudx, t6_dudy, t6_dvdx, t6_dvdy;
reg signed [21:0] t6_uc, t6_vc;
reg t6_steep, t6_textured, t6_centre;
reg [2:0] t6_pick;
reg [7:0] t6_slot;
always @(posedge clk) begin
    t6_dudx <= true_slope(t5_au, t5_ugx);  t6_dudy <= true_slope(t5_bu, t5_ugy);
    t6_dvdx <= true_slope(t5_av, t5_vgx);  t6_dvdy <= true_slope(t5_bv, t5_vgy);
    t6_uc <= t5_uc;  t6_vc <= t5_vc;
    t6_steep <= t5_steep;  t6_textured <= t5_textured;  t6_slot <= t5_slot;  t6_centre <= t5_centre;  t6_pick <= t5_pick;
end

//===== T7: the two screen steps' lengths; the anchor's step to the centre, in quarter pixels x the TRUE slopes =====
//(2026-11-18, THE ANCHOR: only used when the anchor is the sample point (centre = 0); the same sums as T4a)
reg [24:0] t7_length_x, t7_length_y;     //one pixel right / one pixel down, in 1/4,096 texel
//(2026-12-05, fix K) length_of's two possible sums (u bigger: u + v / 2; v bigger: v + u / 2) are BOTH made, beside
//the compare, and the compare only picks one. Before, the pick came first and one adder followed it: size -> compare
//-> pick -> add in a row, 13 steps, short wires and still -0.59 ns (H17; also slow in H16, H19). The same numbers.
//(kept wires: so the sums are not folded back into one adder behind the pick)
//(2026-12-05, later: K as first written changed NOTHING in what Gowin built: 48 adder cells and 249 LUTs either way,
//tried alone. What it takes: the sizes themselves on kept wires, made as "turn every bit over if negative, then add
//the sign bit" (an adder with two real operands, not "~x + 1" behind a pick), and the compare on a kept wire too:
//120 adder cells, 71 LUTs, 4 steps in a row where there were 8 alone and 12 - 14 in the whole design.
//tools/logic_depth.py lists such rows from the synthesized netlist.)
wire [23:0] t6_flip_ux /* synthesis syn_keep = 1 */;
wire [23:0] t6_flip_vx /* synthesis syn_keep = 1 */;
wire [23:0] t6_flip_uy /* synthesis syn_keep = 1 */;
wire [23:0] t6_flip_vy /* synthesis syn_keep = 1 */;
assign t6_flip_ux = t6_dudx ^ {24{t6_dudx[23]}};
assign t6_flip_vx = t6_dvdx ^ {24{t6_dvdx[23]}};
assign t6_flip_uy = t6_dudy ^ {24{t6_dudy[23]}};
assign t6_flip_vy = t6_dvdy ^ {24{t6_dvdy[23]}};
wire [23:0] t6_size_ux /* synthesis syn_keep = 1 */;
wire [23:0] t6_size_vx /* synthesis syn_keep = 1 */;
wire [23:0] t6_size_uy /* synthesis syn_keep = 1 */;
wire [23:0] t6_size_vy /* synthesis syn_keep = 1 */;
assign t6_size_ux = t6_flip_ux + {23'd0, t6_dudx[23]};      //= size_of(t6_dudx)
assign t6_size_vx = t6_flip_vx + {23'd0, t6_dvdx[23]};
assign t6_size_uy = t6_flip_uy + {23'd0, t6_dudy[23]};
assign t6_size_vy = t6_flip_vy + {23'd0, t6_dvdy[23]};
wire t6_x_u_bigger /* synthesis syn_keep = 1 */;
wire t6_y_u_bigger /* synthesis syn_keep = 1 */;
assign t6_x_u_bigger = (t6_size_ux > t6_size_vx);
assign t6_y_u_bigger = (t6_size_uy > t6_size_vy);
wire [24:0] t6_x_u_long /* synthesis syn_keep = 1 */;
wire [24:0] t6_x_v_long /* synthesis syn_keep = 1 */;
wire [24:0] t6_y_u_long /* synthesis syn_keep = 1 */;
wire [24:0] t6_y_v_long /* synthesis syn_keep = 1 */;
assign t6_x_u_long = {1'b0, t6_size_ux} + {2'b00, t6_size_vx[23:1]};
assign t6_x_v_long = {1'b0, t6_size_vx} + {2'b00, t6_size_ux[23:1]};
assign t6_y_u_long = {1'b0, t6_size_uy} + {2'b00, t6_size_vy[23:1]};
assign t6_y_v_long = {1'b0, t6_size_vy} + {2'b00, t6_size_uy[23:1]};
reg signed [26:0] t7_ux, t7_uy, t7_vx, t7_vy;
reg signed [21:0] t7_uc, t7_vc;
reg signed [23:0] t7_dudx, t7_dudy, t7_dvdx, t7_dvdy;
reg t7_steep, t7_textured, t7_centre;
reg [7:0] t7_slot;
always @(posedge clk) begin
    t7_length_x <= t6_x_u_bigger ? t6_x_u_long : t6_x_v_long;     //= length_of(size_of(t6_dudx), size_of(t6_dvdx))
    t7_length_y <= t6_y_u_bigger ? t6_y_u_long : t6_y_v_long;
    t7_ux <= t6_q_ux;  t7_uy <= t6_q_uy;       //= quarters(t6_dudx, t6_pick[1], t6_pick[0]) ...
    t7_vx <= t6_q_vx;  t7_vy <= t6_q_vy;
    t7_uc <= t6_uc;  t7_vc <= t6_vc;
    t7_dudx <= t6_dudx;  t7_dudy <= t6_dudy;  t7_dvdx <= t6_dvdx;  t7_dvdy <= t6_dvdy;
    t7_steep <= t6_steep;  t7_textured <= t6_textured;  t7_slot <= t6_slot;  t7_centre <= t6_centre;
end

//===== T8: the longer step, x 1.406 (1 + 1/4 + 1/8 + 1/32: about the square root of 2, so the top bit ROUNDS log2);
//          the centre: the anchor as it is (it IS the centre), or the sample point + both steps (as T4b) =====
wire [24:0] t7_longest = (t7_length_x > t7_length_y) ? t7_length_x : t7_length_y;
reg [25:0] t8_scaled;
reg signed [21:0] t8_uc, t8_vc;          //u, v at the quad's centre
reg signed [23:0] t8_dudx, t8_dudy, t8_dvdx, t8_dvdy;
reg t8_steep, t8_textured;
reg [7:0] t8_slot;
always @(posedge clk) begin
    t8_scaled <= {1'b0, t7_longest} + {3'b000, t7_longest[24:2]} + {4'b0000, t7_longest[24:3]} + {6'b000000, t7_longest[24:5]};
    t8_uc <= t7_centre ? t7_uc : to_centre(t7_uc, t7_ux, t7_uy);
    t8_vc <= t7_centre ? t7_vc : to_centre(t7_vc, t7_vx, t7_vy);
    t8_dudx <= t7_dudx;  t8_dudy <= t7_dudy;  t8_dvdx <= t7_dvdx;  t8_dvdy <= t7_dvdy;
    t8_steep <= t7_steep;  t8_textured <= t7_textured;  t8_slot <= t7_slot;
end

//===== T9: the level = the top bit's place - 12 (1 texel a pixel = 4,096), not under 0; the 4 pixels =====
wire [4:0] t8_top = top_bit(t8_scaled);
//(2026-12-05, fix N) the 4 pixels as plain adds and subtracts: first centre - dx (the LEFT pixels' side) and
//centre + dx (the RIGHT ones'), each made once, then - dy (the upper pixels) or + dy (the lower). Before, each pixel
//was "centre + (-dx) + (-dy)" and Gowin built every "-" as a row of single steps in front of the adders: 17 steps,
//-0.47 ns (build H21). The same numbers: pixel_of is kept above, and test/pixel_sides_equal_tb.v compares the two.
//(kept wires: so the two sides stay shared adders)
wire signed [28:0] t8_u_left /* synthesis syn_keep = 1 */;
wire signed [28:0] t8_u_right /* synthesis syn_keep = 1 */;
wire signed [28:0] t8_v_left /* synthesis syn_keep = 1 */;
wire signed [28:0] t8_v_right /* synthesis syn_keep = 1 */;
assign t8_u_left = $signed({t8_uc, 5'd0}) - t8_dudx;
assign t8_u_right = $signed({t8_uc, 5'd0}) + t8_dudx;
assign t8_v_left = $signed({t8_vc, 5'd0}) - t8_dvdx;
assign t8_v_right = $signed({t8_vc, 5'd0}) + t8_dvdx;
//a side -+ half the down slope, cut to 22 bits as pixel_of does
function signed [21:0] pixel_from_side(input signed [28:0] side, input signed [23:0] dy, input down_);
    reg signed [28:0] sum;
    begin
        sum = down_ ? (side + dy) : (side - dy);
        pixel_from_side = clamp22(sum >>> 5);
    end
endfunction
always @(posedge clk) begin
    level <= t8_steep ? 4'd15 : (t8_top < 5'd12) ? 4'd0 : (t8_top - 5'd12);
    u[0 * 22 +: 22] <= pixel_from_side(t8_u_left, t8_dudy, 1'b0);       //= pixel_of(t8_uc, t8_dudx, t8_dudy, 0, 0)
    u[1 * 22 +: 22] <= pixel_from_side(t8_u_right, t8_dudy, 1'b0);      //                                  1, 0
    u[2 * 22 +: 22] <= pixel_from_side(t8_u_left, t8_dudy, 1'b1);       //                                  0, 1
    u[3 * 22 +: 22] <= pixel_from_side(t8_u_right, t8_dudy, 1'b1);      //                                  1, 1
    v[0 * 22 +: 22] <= pixel_from_side(t8_v_left, t8_dvdy, 1'b0);
    v[1 * 22 +: 22] <= pixel_from_side(t8_v_right, t8_dvdy, 1'b0);
    v[2 * 22 +: 22] <= pixel_from_side(t8_v_left, t8_dvdy, 1'b1);
    v[3 * 22 +: 22] <= pixel_from_side(t8_v_right, t8_dvdy, 1'b1);
    textured_out <= t8_textured;
    slot_out <= t8_slot;
end

//===== (2026-12-05, fix T) the quarter steps, each from ONE adder (quarter_step, at the end of this file) =====
//quarters() adds (x 3) and then picks among 3x, x, -x, -3x: the two "-" came after the adder as rows of single steps
//(10 - 11 steps in a row in the synthesized design, tools/logic_depth.py). The same four numbers are x + 2x, x + 0,
//x - 2x and x - 4x: the pick now chooses the adder's second number, in front of it.
quarter_step q_ta_ux (.slope(t3_au[23:0]), .far_side(t3_pick[1]), .second_sample(t3_pick[0]), .step(t3_q_ux));
quarter_step q_ta_uy (.slope(t3_bu[23:0]), .far_side(t3_pick[2]), .second_sample(t3_pick[0]), .step(t3_q_uy));
quarter_step q_ta_vx (.slope(t3_av[23:0]), .far_side(t3_pick[1]), .second_sample(t3_pick[0]), .step(t3_q_vx));
quarter_step q_ta_vy (.slope(t3_bv[23:0]), .far_side(t3_pick[2]), .second_sample(t3_pick[0]), .step(t3_q_vy));
quarter_step q_t7_ux (.slope(t6_dudx), .far_side(t6_pick[1]), .second_sample(t6_pick[0]), .step(t6_q_ux));
quarter_step q_t7_uy (.slope(t6_dudy), .far_side(t6_pick[2]), .second_sample(t6_pick[0]), .step(t6_q_uy));
quarter_step q_t7_vx (.slope(t6_dvdx), .far_side(t6_pick[1]), .second_sample(t6_pick[0]), .step(t6_q_vx));
quarter_step q_t7_vy (.slope(t6_dvdy), .far_side(t6_pick[2]), .second_sample(t6_pick[0]), .step(t6_q_vy));

endmodule

// quarter_step (2026-12-05, fix T): slope x 3, x 1, x -1 or x -3 (near side: 3 or 1; far side: -1 or -3), as texture_coords'
// quarters() gives them, from one adder:
//     x 3 = x + 2x        x 1 = x + 0        x -1 = x - 2x        x -3 = x - 4x
// A subtract is "+ every bit turned over + 1": the + 1 rides in as the adder's carry. (kept wires: so the pick stays in
// front of the adder and the adder stays an adder)
module quarter_step (
    input wire signed [23:0] slope,
    input wire far_side,
    input wire second_sample,
    output wire signed [26:0] step
);
wire signed [26:0] once = slope;                        //(the sign repeated up to 27 bits)
wire [26:0] other /* synthesis syn_keep = 1 */;
assign other = far_side ? (second_sample ? ~(once <<< 2) : ~(once <<< 1))        //- 4x or - 2x (with the carry)
                        : (second_sample ? 27'd0 : (once <<< 1));                //+ 0 or + 2x
wire [26:0] sum /* synthesis syn_keep = 1 */;
assign sum = once + other + {26'd0, far_side};
assign step = sum;
endmodule
