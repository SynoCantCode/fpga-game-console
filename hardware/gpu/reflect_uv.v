// reflect_uv.v (2026-11-20; the DUAL-PARABOLOID map since 2026-11-21)
// REFLECTIONS: WHERE A CORNER LOOKS IN THE SURROUNDINGS PICTURE. The math is test/reflect/reflect_model.py's
// reflect_triangle (dual_half_uv, dual_pick, recip_of), number for number (test: test/reflect_uv_tb.v with
// test/reflect/reflect_uv_check.py). The plan: docs/GPU_transparency_reflections_plan.md (the user's choices of
// 2026-11-19 / 11-20: the picture fixed to the WORLD, one pass; 2026-11-21: the dual-paraboloid map, no bad direction).
//
// THE PICTURE: TWO SQUARES side by side, each 2^log2s x 2^log2s texels (the picture is 2^(log2s + 1) wide):
//   the LEFT half ("sky")     holds the directions round the FRAME's -z:   rho = (Rx, Ry) / (1 - Rz)
//   the RIGHT half ("ground") holds the directions round the FRAME's +z:   rho = (Rx, Ry) / (1 + Rz)
// (the demos' FRAME puts z straight down in the world). rho is 0 at the half's axis, 1 on the horizon (where both halves
// give the same rho), and each square reaches |rho_x|, |rho_y| = 16 / 11: the halves OVERLAP by 20 degrees or more
// either side of the horizon.
//   R  = 2 (N.V) N - V                the bounce direction (camera space): N the turned normal, V the way to the camera
//   Rf = FRAME x R                    turned into the picture's frame (the program's 3 x 3, set once a frame)
//   den = 1 -+ Rf_z (at least 1/64), p = (Rf_x, Rf_y) x 11 / 16, rho' = p / den held to +-1.0
//   u = 1/2 + rho'_x / 2, v = 1/2 - rho'_y / 2 of the half, in 1/256 texel; the ground half's u + the half's width
// THE HALF IS CHOSEN PER TRIANGLE: the ground half when its 3 corners' Rf_z add up to more than 0, else the sky half;
// all 3 corners use it (so no triangle's blend crosses from one half into the other: no seam, no bad direction).
// Both halves are worked out for every corner (two reciprocals); the choice is made on the last move.
// HOW THE TRIANGLE'S CHOICE REACHES ITS CORNERS: a triangle's corners enter 3 moves apart (corner 0 first), so when corner
// 2 is on move 24 its Rf_z is on move 23 and corners 1 and 0 are 3 and 6 moves ahead: their Rf_z are the ones of 3 and
// 6 moves ago (two short lines). The sum's sign ("pick") is loaded on corner 2's move 24 and rides on with it. On the
// last move a corner of tag k reads the pick of the corner 2 - k triangles' corners behind it: corner 0 the pick on
// station 28 (corner 2 is 6 moves behind it), corner 1 station 31, corner 2 its own on station 34 (tag: which corner of
// its triangle it is, from projection: the tag of the corner on station 34). On the moves between, the pick is junk
// that nobody reads.
//
// IT SITS IN THE LIGHT UNIT (lighting.v), which already has N, V and N.V for SHINE, and moves on the light unit's
// "advance". It is a plain assembly line: a new number may enter on every move (a corner comes every third move;
// the moves between carry numbers nobody reads). The MOVES are the light unit's (move 1 = the corner goes in):
//   8        N (the turned normal, 3 x 16 bits, 16,384 = 1.0) is taken, and waits in a LUT memory to move 19
//   20  P    nv x N (3 multiplies, 16 x 16 bits)                       (nv: the light unit's register of move 19)
//   21  R    R = (that + 4,096) / 2^13 - V, held to +-16,384           (V: the light unit's registers of move 18)
//   22  F    FRAME x R: 9 multiplies (16 x 16 bits), one per entry
//   23  W    each row's 3 products added, + a half, / 2^14, held to +-16,384: Rf
//   24  A    the two dens (1 - Rf_z, 1 + Rf_z, at least 1/64); p = (Rf_x, Rf_y) x 11 / 16 (they wait for move 32);
//            the triangle's pick (Rf_z + the Rf_z of 3 and 6 moves ago > 0)
//   25  FIND each den's top 1 bit: e = 15 - its place
//   26  SHIFT m = den moved up by e (its top 1 on bit 15: m / 2^15 = 1 .. 2)
//   27  TABLE r0 = 1 / m from m's 6 bits after its top 1 (64 rows, Q0.17)
//   28  MR   m x r0 (1 multiply a half: 16 x 17 bits)
//   29  D    d = 1 - m x r0 (small: in units of 2^-24)
//   30  RD   r0 x d (1 multiply a half: 17 x 18 bits)
//   31  R1   r1 = r0 + r0 x d: 1 / m within 7 parts in 100,000 (Newton's method, one round: the reciprocal unit's way)
//   32  Q    p x r1 (4 multiplies: x and y, each half: 16 x 18 bits)
//   33  SH   rho' = that >> (18 - e), held to +-16,384
//   34  PL   + 1.0, x the picture's size, held inside the half: u, v of each half (the ground half's u + its width)
//   35  UV   the triangle's half: u, v (loaded on move 35)
// WHY THE FRAME TURN IS 9 MULTIPLIERS AND NOT 3 SHARED OVER 3 MOVES: shared, the three rows come out on three moves
// and Rf is complete 2 moves later, so u, v would be ready on move 37; projection's line would then have to be 38
// stations long, and with 38 its clipper's queue (16 corners) could overflow (5 later triangles behind a cut one
// instead of 4). At 35 every number fits as it is.
// THE MULTIPLIERS (the board faults of 2026-11-20, hardware/gpu/lamp_light3.v line 264, projection.v s15_nz,
// clipper.v line 153): every operand is on a KEPT wire, so no register of another part is packed into a multiplier
// block; every block has only its product register, on this unit's "advance"; no add before a multiply; every
// product fits one block (the widest is 16 x 18 bits signed). 20 blocks, as the sphere map had (it had 3 squares,
// 3 in its inverse square root and 2 for D where this has 2 + 2 in the reciprocals and 4 for rho).
//
// NUMBERS: N, V, R, Rf 16-bit signed (16,384 = 1.0); nv 0 .. 16,384; the FRAME's 9 entries Q1.14 signed, row i
// column j at bits 16 x (3 i + j); log2s 3 .. 10 (one half's width = height in texels, a power of 2);
// u 0 .. 2^(9 + log2s) - 1 (19 bits), v 0 .. 2^(8 + log2s) - 1 (18 bits).

module reflect_uv (
    input wire clk,
    input wire advance,

    input wire signed [15:0] normal_x,      //the turned normal: read on move 8 (lighting.v's h0, h1, h2)
    input wire signed [15:0] normal_y,
    input wire signed [15:0] normal_z,
    input wire [14:0] nv,                   //N.V, 0 .. 16,384: read on move 20 (lighting.v's nv, loaded on move 19)
    input wire signed [15:0] view_x,        //V: read on move 21 (lighting.v's v_x, v_y, v_z, loaded on move 18)
    input wire signed [15:0] view_y,
    input wire signed [15:0] view_z,
    input wire [1:0] tag,                   //which corner of its triangle the corner on station 34 is (read on move 35)

    input wire [143:0] frame,               //the settings (unchanged while a corner is in moves 8 - 35)
    input wire [3:0] log2s,

    output reg [18:0] u,                    //loaded on move 35
    output reg [17:0] v
);

localparam signed [15:0] ONE = 16'sd16384;
localparam [15:0] DEN_MIN = 16'd256;        //1 / 64: a den is held to at least this (test/reflect/reflect_model.py)

//===== Small helpers =====
function signed [15:0] hold_one(input signed [33:0] a);              //held to -16,384 .. 16,384
    hold_one = (a > 34'sd16384) ? 16'sd16384 : (a < -34'sd16384) ? -16'sd16384 : a[15:0];
endfunction
//a den: 1.0 + a (a = Rf_z or -Rf_z: 0 .. 32,768), held to at least DEN_MIN
function [15:0] den_of(input signed [16:0] a);
    den_of = (a < $signed({1'b0, DEN_MIN})) ? DEN_MIN : a[15:0];
endfunction
//p = a x 11 / 16 = (8 a + 2 a + a) / 16, rounded down (no multiplier: two adders)
function signed [15:0] prescale(input signed [15:0] a);
    reg signed [19:0] sum;
    begin
        sum = ($signed({a, 3'd0}) + $signed({{2{a[15]}}, a, 1'b0})) + $signed({{4{a[15]}}, a});
        prescale = sum[19:4];
    end
endfunction
//e = 15 - (the place of the top 1 bit) of a den (DEN_MIN .. 32,768: its top 1 is on bit 8 .. 15, so e = 0 .. 7)
function [2:0] lead_shift(input [15:0] d);
    lead_shift = d[15] ? 3'd0 : d[14] ? 3'd1 : d[13] ? 3'd2 : d[12] ? 3'd3 :
                 d[11] ? 3'd4 : d[10] ? 3'd5 : d[9] ? 3'd6 : 3'd7;
endfunction
//rho' = q >> (18 - e), held to -16,384 .. 16,384 (q = p x r1: 16 x 17 bits, at most 2^31 in size)
function signed [15:0] rho_of(input signed [33:0] q, input [2:0] e);
    reg signed [33:0] shifted;
    begin
        shifted = q >>> (5'd18 - {2'd0, e});
        rho_of = hold_one(shifted);
    end
endfunction
//one of u, v: a = 1.0 + rho' (or 1.0 - rho'), 0 .. 2.0 = 32,768; x the half's size / 2.0 in 1/256 texel, held inside
//the half (as the sphere map's was)
function [17:0] place_of(input signed [16:0] a, input [3:0] l);
    reg [32:0] wide;
    begin
        wide = {18'd0, a[14:0]} << l;
        place_of = a[16] ? 18'd0 : a[15] ? ((18'd256 << l) - 18'd1) : wide[24:7];
    end
endfunction
//THE TABLE: 1 / m for m / 2^15 = 1 + (row + 1/2) / 64, Q0.17 (reflect_model.py RECIP_ROWS: made by its formula)
function [16:0] recip_row(input [5:0] row);
    case (row)
        6'd0: recip_row = 17'd130056;
        6'd1: recip_row = 17'd128070;
        6'd2: recip_row = 17'd126144;
        6'd3: recip_row = 17'd124276;
        6'd4: recip_row = 17'd122461;
        6'd5: recip_row = 17'd120699;
        6'd6: recip_row = 17'd118987;
        6'd7: recip_row = 17'd117323;
        6'd8: recip_row = 17'd115705;
        6'd9: recip_row = 17'd114131;
        6'd10: recip_row = 17'd112599;
        6'd11: recip_row = 17'd111107;
        6'd12: recip_row = 17'd109655;
        6'd13: recip_row = 17'd108240;
        6'd14: recip_row = 17'd106861;
        6'd15: recip_row = 17'd105517;
        6'd16: recip_row = 17'd104206;
        6'd17: recip_row = 17'd102928;
        6'd18: recip_row = 17'd101680;
        6'd19: recip_row = 17'd100462;
        6'd20: recip_row = 17'd99273;
        6'd21: recip_row = 17'd98112;
        6'd22: recip_row = 17'd96978;
        6'd23: recip_row = 17'd95870;
        6'd24: recip_row = 17'd94787;
        6'd25: recip_row = 17'd93727;
        6'd26: recip_row = 17'd92692;
        6'd27: recip_row = 17'd91679;
        6'd28: recip_row = 17'd90688;
        6'd29: recip_row = 17'd89718;
        6'd30: recip_row = 17'd88768;
        6'd31: recip_row = 17'd87839;
        6'd32: recip_row = 17'd86929;
        6'd33: recip_row = 17'd86037;
        6'd34: recip_row = 17'd85164;
        6'd35: recip_row = 17'd84308;
        6'd36: recip_row = 17'd83469;
        6'd37: recip_row = 17'd82646;
        6'd38: recip_row = 17'd81840;
        6'd39: recip_row = 17'd81049;
        6'd40: recip_row = 17'd80274;
        6'd41: recip_row = 17'd79513;
        6'd42: recip_row = 17'd78766;
        6'd43: recip_row = 17'd78034;
        6'd44: recip_row = 17'd77314;
        6'd45: recip_row = 17'd76608;
        6'd46: recip_row = 17'd75915;
        6'd47: recip_row = 17'd75234;
        6'd48: recip_row = 17'd74565;
        6'd49: recip_row = 17'd73908;
        6'd50: recip_row = 17'd73263;
        6'd51: recip_row = 17'd72629;
        6'd52: recip_row = 17'd72005;
        6'd53: recip_row = 17'd71392;
        6'd54: recip_row = 17'd70790;
        6'd55: recip_row = 17'd70198;
        6'd56: recip_row = 17'd69615;
        6'd57: recip_row = 17'd69042;
        6'd58: recip_row = 17'd68478;
        6'd59: recip_row = 17'd67924;
        6'd60: recip_row = 17'd67378;
        6'd61: recip_row = 17'd66841;
        6'd62: recip_row = 17'd66313;
        6'd63: recip_row = 17'd65793;
        default: recip_row = 17'd0;
    endcase
endfunction

//===== Move 8: N waits for move 19 (a LUT-memory line, 12 moves: taken on move 8, out on move 19) =====
wire signed [15:0] n19_x, n19_y, n19_z;
delay_lut #(.WIDTH(48), .DELAY(12), .START(5)) wait_normal (.clk(clk), .advance(advance),
    .in({normal_z, normal_y, normal_x}), .out({n19_z, n19_y, n19_x}));

//===== Move 20: P: nv x N =====
//(nv on THREE kept wires, one a multiply: as one wire Gowin passed it from block to block on their "shift chain")
wire signed [15:0] p_nv0 /* synthesis syn_keep = 1 */;
wire signed [15:0] p_nv1 /* synthesis syn_keep = 1 */;
wire signed [15:0] p_nv2 /* synthesis syn_keep = 1 */;
wire signed [15:0] p_nx /* synthesis syn_keep = 1 */;
wire signed [15:0] p_ny /* synthesis syn_keep = 1 */;
wire signed [15:0] p_nz /* synthesis syn_keep = 1 */;
assign p_nv0 = {1'b0, nv};
assign p_nv1 = {1'b0, nv};
assign p_nv2 = {1'b0, nv};
assign p_nx = n19_x;
assign p_ny = n19_y;
assign p_nz = n19_z;
wire signed [31:0] p_x_now, p_y_now, p_z_now;
assign p_x_now = p_nv0 * p_nx;
assign p_y_now = p_nv1 * p_ny;
assign p_z_now = p_nv2 * p_nz;
reg signed [31:0] p_x, p_y, p_z;
always @(posedge clk) if (advance) begin
    p_x <= p_x_now;  p_y <= p_y_now;  p_z <= p_z_now;
end

//===== Move 21: R = (nv x N + 4,096) / 2^13 - V, held to +-1.0 =====
//(2026-12-04, fix G) (P + 4,096) >> 13 = (P >> 13) + P's bit 12, so the rounding rides in as the carry of the ONE
//subtract instead of its own 34-bit adder first (H10's tightest path: 17 steps, 10 of them that rounding add)
wire signed [33:0] r_x_now = ($signed({{2{p_x[31]}}, p_x}) >>> 13) - view_x + $signed({33'd0, p_x[12]});
wire signed [33:0] r_y_now = ($signed({{2{p_y[31]}}, p_y}) >>> 13) - view_y + $signed({33'd0, p_y[12]});
wire signed [33:0] r_z_now = ($signed({{2{p_z[31]}}, p_z}) >>> 13) - view_z + $signed({33'd0, p_z[12]});
reg signed [15:0] r_x, r_y, r_z;
always @(posedge clk) if (advance) begin
    r_x <= hold_one(r_x_now);  r_y <= hold_one(r_y_now);  r_z <= hold_one(r_z_now);
end

//===== Move 22: F: the 9 products FRAME[i][j] x R[j] (each on its own block; the entries on kept wires) =====
wire signed [15:0] f_r0 /* synthesis syn_keep = 1 */;
wire signed [15:0] f_r1 /* synthesis syn_keep = 1 */;
wire signed [15:0] f_r2 /* synthesis syn_keep = 1 */;
assign f_r0 = r_x;
assign f_r1 = r_y;
assign f_r2 = r_z;
genvar fi;
generate
    for (fi = 0; fi < 3; fi = fi + 1) begin : row
        wire signed [15:0] c0 /* synthesis syn_keep = 1 */;
        wire signed [15:0] c1 /* synthesis syn_keep = 1 */;
        wire signed [15:0] c2 /* synthesis syn_keep = 1 */;
        assign c0 = frame[16 * (3 * fi + 0) +: 16];
        assign c1 = frame[16 * (3 * fi + 1) +: 16];
        assign c2 = frame[16 * (3 * fi + 2) +: 16];
        wire signed [31:0] f0_now, f1_now, f2_now;
        assign f0_now = c0 * f_r0;
        assign f1_now = c1 * f_r1;
        assign f2_now = c2 * f_r2;
        reg signed [31:0] f0, f1, f2;
        always @(posedge clk) if (advance) begin
            f0 <= f0_now;  f1 <= f1_now;  f2 <= f2_now;
        end
        //===== Move 23: W: the row's sum, + a half, / 2^14, held to +-1.0: one part of Rf =====
        //(the products on kept wires: the sum is plain adders, not the blocks' own adders chained by their cascade)
        wire signed [31:0] g0 /* synthesis syn_keep = 1 */;
        wire signed [31:0] g1 /* synthesis syn_keep = 1 */;
        wire signed [31:0] g2 /* synthesis syn_keep = 1 */;
        assign g0 = f0;
        assign g1 = f1;
        assign g2 = f2;
        //(2026-12-05, fix L) the same sum as a TREE: (g0 + g1) and (g2 + the half) side by side, then the two added.
        //As one line Gowin built the "+ 8,192" as a row of single steps AFTER the adders (16 steps to w, -0.54 ns
        //in H16; in every build's worst list). The same number. (kept wires: so the tree stays a tree)
        wire signed [33:0] sum_pair /* synthesis syn_keep = 1 */;
        wire signed [33:0] sum_third /* synthesis syn_keep = 1 */;
        assign sum_pair = $signed({{2{g0[31]}}, g0}) + $signed({{2{g1[31]}}, g1});
        assign sum_third = $signed({{2{g2[31]}}, g2}) + 34'sd8192;
        wire signed [33:0] sum = sum_pair + sum_third;
        wire signed [33:0] shrunk = sum >>> 14;
        reg signed [15:0] w;
        always @(posedge clk) if (advance)
            w <= hold_one(shrunk);
    end
endgenerate
wire signed [15:0] rf_x = row[0].w, rf_y = row[1].w, rf_z = row[2].w;

//===== Move 24: A: the two dens, p, and the triangle's pick =====
//the Rf_z of 3 and 6 moves ago (the corners 3 and 6 stations ahead: when this is a triangle's corner 2, its corners 1, 0)
wire signed [15:0] rf_z_3, rf_z_6;
delay_lut #(.WIDTH(16), .DELAY(3), .START(1)) wait_z_3 (.clk(clk), .advance(advance), .in(rf_z), .out(rf_z_3));
delay_lut #(.WIDTH(16), .DELAY(3), .START(4)) wait_z_6 (.clk(clk), .advance(advance), .in(rf_z_3), .out(rf_z_6));
wire signed [17:0] z_sum = {{2{rf_z[15]}}, rf_z} + {{2{rf_z_3[15]}}, rf_z_3} + {{2{rf_z_6[15]}}, rf_z_6};
reg [15:0] den_s, den_g;                    //the sky half's 1 - Rf_z, the ground half's 1 + Rf_z
reg signed [15:0] px, py;                   //p = (Rf_x, Rf_y) x 11 / 16
reg [34:24] pick;                           //pick[k]: the pick of the corner on station k (1 = the ground half)
always @(posedge clk) if (advance) begin
    den_s <= den_of(17'sd16384 - {rf_z[15], rf_z});
    den_g <= den_of(17'sd16384 + {rf_z[15], rf_z});
    px <= prescale(rf_x);
    py <= prescale(rf_y);
    pick <= {pick[33:24], z_sum > 18'sd0};
end
//p waits for move 32 (taken on move 25, out on move 31)
wire signed [15:0] px31, py31;
delay_lut #(.WIDTH(32), .DELAY(7), .START(8)) wait_p (.clk(clk), .advance(advance), .in({py, px}), .out({py31, px31}));

//===== Moves 25 - 31: the two reciprocals 1 / den (one for each half: "s" sky, "g" ground) =====
//FIND (25), SHIFT (26), TABLE (27), MR (28), D (29), RD (30), R1 (31): see the header
reg [15:0] s25_den, g25_den;
reg [2:0] s25_e, g25_e;
reg [15:0] s26_m, g26_m;
reg [16:0] s27_r0 /* synthesis syn_romstyle = "logic" */;
reg [16:0] g27_r0 /* synthesis syn_romstyle = "logic" */;
reg [15:0] s27_m, g27_m;
//the multipliers' operands on kept wires
wire [15:0] s_mr_m /* synthesis syn_keep = 1 */;
wire [16:0] s_mr_r0 /* synthesis syn_keep = 1 */;
wire [15:0] g_mr_m /* synthesis syn_keep = 1 */;
wire [16:0] g_mr_r0 /* synthesis syn_keep = 1 */;
assign s_mr_m = s27_m;
assign s_mr_r0 = s27_r0;
assign g_mr_m = g27_m;
assign g_mr_r0 = g27_r0;
wire [32:0] s_mr_now, g_mr_now;
assign s_mr_now = s_mr_m * s_mr_r0;
assign g_mr_now = g_mr_m * g_mr_r0;
reg [32:0] s28_mr, g28_mr;                  //m x r0: about 2^32
reg [16:0] s28_r0, g28_r0;
//d = (2^32 - m x r0) / 2^8: within +-131,071 (measured over every den: at most 130,048)
//(the products on KEPT wires: without them Gowin folded the subtraction into the block's own adder, "+ C, subtract",
//with d's register as the block's output register; kept, the block is a plain multiply and the subtraction plain logic)
wire [32:0] s_mr_kept /* synthesis syn_keep = 1 */;
wire [32:0] g_mr_kept /* synthesis syn_keep = 1 */;
assign s_mr_kept = s28_mr;
assign g_mr_kept = g28_mr;
wire signed [34:0] s_miss = 35'sd4294967296 - $signed({2'b00, s_mr_kept});
wire signed [34:0] g_miss = 35'sd4294967296 - $signed({2'b00, g_mr_kept});
reg signed [17:0] s29_d, g29_d;
reg [16:0] s29_r0, g29_r0;
wire signed [17:0] s_rd_r0 /* synthesis syn_keep = 1 */;
wire signed [17:0] s_rd_d /* synthesis syn_keep = 1 */;
wire signed [17:0] g_rd_r0 /* synthesis syn_keep = 1 */;
wire signed [17:0] g_rd_d /* synthesis syn_keep = 1 */;
assign s_rd_r0 = {1'b0, s29_r0};
assign s_rd_d = s29_d;
assign g_rd_r0 = {1'b0, g29_r0};
assign g_rd_d = g29_d;
wire signed [35:0] s_rd_now, g_rd_now;
assign s_rd_now = s_rd_r0 * s_rd_d;
assign g_rd_now = g_rd_r0 * g_rd_d;
reg signed [35:0] s30_rd, g30_rd;           //r0 x d, in units of 2^-41
reg [16:0] s30_r0, g30_r0;
wire signed [35:0] s_r1_sum = $signed({19'd0, s30_r0}) + (s30_rd >>> 24);
wire signed [35:0] g_r1_sum = $signed({19'd0, g30_r0}) + (g30_rd >>> 24);
reg [16:0] s31_r1, g31_r1;                  //1 / m, Q0.17 (under 2^17: measured, at most 131,064)
//e rides from move 25 to move 33 (where rho' is shifted by it)
wire [2:0] s32_e, g32_e;
delay_lut #(.WIDTH(6), .DELAY(7), .START(10)) wait_e (.clk(clk), .advance(advance), .in({g25_e, s25_e}), .out({g32_e, s32_e}));
always @(posedge clk) if (advance) begin
    //FIND
    s25_den <= den_s;                    g25_den <= den_g;
    s25_e <= lead_shift(den_s);          g25_e <= lead_shift(den_g);
    //SHIFT
    s26_m <= s25_den << s25_e;           g26_m <= g25_den << g25_e;
    //TABLE
    s27_r0 <= recip_row(s26_m[14:9]);    g27_r0 <= recip_row(g26_m[14:9]);
    s27_m <= s26_m;                      g27_m <= g26_m;
    //MR
    s28_mr <= s_mr_now;                  g28_mr <= g_mr_now;
    s28_r0 <= s27_r0;                    g28_r0 <= g27_r0;
    //D
    s29_d <= s_miss[25:8];               g29_d <= g_miss[25:8];
    s29_r0 <= s28_r0;                    g29_r0 <= g28_r0;
    //RD
    s30_rd <= s_rd_now;                  g30_rd <= g_rd_now;
    s30_r0 <= s29_r0;                    g30_r0 <= g29_r0;
    //R1
    s31_r1 <= s_r1_sum[16:0];            g31_r1 <= g_r1_sum[16:0];
end

//===== Move 32: Q: p x r1 (x and y, each half) =====
wire signed [15:0] q_px /* synthesis syn_keep = 1 */;
wire signed [15:0] q_py /* synthesis syn_keep = 1 */;
wire signed [17:0] q_rs /* synthesis syn_keep = 1 */;
wire signed [17:0] q_rg /* synthesis syn_keep = 1 */;
wire signed [15:0] q_px2 /* synthesis syn_keep = 1 */;
wire signed [15:0] q_py2 /* synthesis syn_keep = 1 */;
assign q_px = px31;
assign q_py = py31;
assign q_px2 = px31;
assign q_py2 = py31;
assign q_rs = {1'b0, s31_r1};
assign q_rg = {1'b0, g31_r1};
wire signed [33:0] q_sx_now, q_sy_now, q_gx_now, q_gy_now;
assign q_sx_now = q_px * q_rs;
assign q_sy_now = q_py * q_rs;
assign q_gx_now = q_px2 * q_rg;
assign q_gy_now = q_py2 * q_rg;
reg signed [33:0] q_sx, q_sy, q_gx, q_gy;
always @(posedge clk) if (advance) begin
    q_sx <= q_sx_now;  q_sy <= q_sy_now;  q_gx <= q_gx_now;  q_gy <= q_gy_now;
end

//===== Move 33: SH: rho' = q >> (18 - e), held to +-1.0 =====
reg signed [15:0] rho_sx, rho_sy, rho_gx, rho_gy;
always @(posedge clk) if (advance) begin
    rho_sx <= rho_of(q_sx, s32_e);  rho_sy <= rho_of(q_sy, s32_e);
    rho_gx <= rho_of(q_gx, g32_e);  rho_gy <= rho_of(q_gy, g32_e);
end

//===== Move 34: PL: each half's u, v (the ground half's u + one half's width: its bit 8 + log2s set) =====
reg [17:0] u_s, v_s, v_g;
reg [18:0] u_g;
always @(posedge clk) if (advance) begin
    u_s <= place_of(17'sd16384 + rho_sx, log2s);
    v_s <= place_of(17'sd16384 - rho_sy, log2s);
    u_g <= {1'b0, place_of(17'sd16384 + rho_gx, log2s)} | (19'd256 << log2s);
    v_g <= place_of(17'sd16384 - rho_gy, log2s);
end

//===== Move 35: UV: the triangle's half =====
//corner 0 reads the pick on station 28 (its corner 2 is 6 moves behind it), corner 1 on station 31, corner 2 its own
wire ground = (tag == 2'd0) ? pick[28] : (tag == 2'd1) ? pick[31] : pick[34];
always @(posedge clk) if (advance) begin
    u <= ground ? u_g : {1'b0, u_s};
    v <= ground ? v_g : v_s;
end

endmodule
