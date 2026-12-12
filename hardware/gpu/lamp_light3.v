// lamp_light3.v
// ONE LAMP'S LIGHT ON ONE CORNER, LAMPS MATH v3 (2026-11-15; simulation only so far): the same job as lamp_light.v
// with NARROWER multiplies, each ~18 x 18 bits = ONE DSP block (v2's 32 x 30-bit multiplies were built from chains of
// blocks: 254 of 298 DSP blocks for the whole chip, and too slow). The math: test/lighting/light_model.py's
// lamp_facing_and_table_fade_v3 and light_corner_lamps3's lamp term, number for number (test: test/lamp_light3_tb.v).
//     lamp amount (each of red, green, blue) = as_amount(lamp colour) x facing x fade / 256
//
// THE IDEA: the facing needs only the DIRECTION to the lamp, so to_lamp is SCALED by its own size to 18 bits (shifted
// right by s, the same for x, y, z): 18 bits of direction whether the lamp is close or far. The fade needs the true
// distance squared: (the scaled one) x 2^(2 s).
//
// WHEN THINGS ARRIVE (as lamp_light.v): the corner's POSITION enters at station 1; its TURNED NORMAL at station 3.
//
// THE STATIONS (one job each; all move on "advance"):
//   1       TO LAMP     lamp - corner (x, y, z), each held to +-2,048 units (28 bits)
//   2       FIND S      how far to shift so the biggest part fits 18 bits signed (0 .. 10)
//   3       SHIFT       ts = to_lamp >> s (each part, 18 bits)                       <- the normal arrives here
//   4       PRODUCTS    ts x ts (x, y, z) and the normal x ts (x, y, z): 18 x 18 and 16 x 18 bits
//   5       SUMS        d2s = the squares added (at least 1); nl = the normal products added
//   6       TRUE D2     d2 = d2s x 2^(2 s) (for the fade); the inverse square root starts (stations 6 - 11)
//   7 - 11  FADE        lamp_fade.v from the true d2 (ready out of 11)
//   12      SCALE NL    nl >> half (half: from the inverse square root)
//   13      TIMES Y     that x y
//   14      FACING      / 2^17, held to 0 .. 16,384
//   15      COLOURED    as_amount(lamp colour) x facing (DSP blocks: 2026-11-15, see station 16)
//   16      FADED       x the fade: one 24 x 9-bit multiply on a DSP block (was two pieces: see station 16)
//   17      / 256       the lamp amounts (out of station 17)
//
// SHINE (2026-11-18; test/lighting/shine_model.py, docs/GPU_clipping_shine_plan.md part 2). A highlight needs two
// DIRECTIONS of length 1 at each corner: L (to the lamp) and V (to the camera). This unit already has everything for
// L: ts (to_lamp scaled to 18 bits) and its inverse square root (y, half), so L = ts x y >> (3 + half), part by part
// (the model's direction_from). V is made by the SAME hardware: the light unit sends the corner through here a third
// time with the "lamp" standing at 0, 0, 0 (the camera's place), and what comes out as that use's L is V. That use's
// facing is then N.V. So no second inverse square root is built. Two more stations beside 12 and 13:
//   3 - 12  ts waits for y in a LUT-memory line (delay_lut, 9 moves: 54 bits)
//   12      Y SHIFTED            y x 2^(17 - half): ONE shifter for the three parts (35 bits)
//   13      DIRECTION PRODUCTS   ts x that (x, y, z: 18 x 36 bits, one DSP block each); the answer is the product
//                                / 2^20 (16,384 = 1.0; it can be 16,385: not held, the model's change 4): out of
//                                station 13
//   (the model says ts x y >> (3 + half): the same number, because ts x y x 2^(17 - half) / 2^20 = ts x y /
//    2^(3 + half). Shifting y BEFORE the multiply takes one shifter; shifting the three products after it took three,
//    about 350 more logic cells.)
// Also handed out for the highlight: the facing (out of station 14) with the bit under it (the camera's N.V is
// rounded with it), and the fade three stations later (out of station 18).
module lamp_light3 (
    input wire clk,
    input wire advance,
    input wire valid_in,

    input wire signed [31:0] corner_x,      //camera-space position (Q16.16), entering station 1
    input wire signed [31:0] corner_y,
    input wire signed [31:0] corner_z,
    input wire signed [15:0] normal_x,      //the turned normal (16,384 = 1.0), entering station 3
    input wire signed [15:0] normal_y,
    input wire signed [15:0] normal_z,
    input wire keep_normal_x,               //(shine, 2026-11-18) 1 = station 3 keeps the normal's x it already holds
                                            //  (the light unit's third use in a row: its x register has moved on)

    input wire signed [31:0] lamp_x,        //the lamp's settings (unchanged while a corner is in stations 1 - 17)
    input wire signed [31:0] lamp_y,
    input wire signed [31:0] lamp_z,
    input wire [26:0] lamp_amount,          //(2026-12-04) the colour's amounts c + c[7], 9 bits each (red, green, blue),
                                            //  worked out AHEAD by the caller (lighting.v keeps them in registers)
    input wire signed [3:0] range,
    input wire table_write,
    input wire table_which,                 //(to lamp_fade.v: which lamp's table is written / read)
    input wire read_which,
    input wire [7:0] table_row,
    input wire [15:0] table_word,

    output reg [22:0] amount_red,           //out of station 17
    output reg [22:0] amount_green,
    output reg [22:0] amount_blue,
    output reg valid_out,

    //===== For SHINE (2026-11-18) =====
    output wire signed [15:0] direction_x,  //out of station 13: the direction to the lamp, length 1 (16,384 = 1.0)
    output wire signed [15:0] direction_y,
    output wire signed [15:0] direction_z,
    output wire [14:0] facing,              //out of station 14: 0 .. 16,384 (what the lamp amounts are made from)
    output wire facing_round,               //  the bit under it: 1 = rounding to the nearest would give 1 more
    output wire [8:0] fade_late             //out of station 18: the fade (0 .. 256) that left station 11
);

localparam signed [32:0] REACH_TOP = 33'sd134217727;      //2^27 - 1
localparam signed [32:0] REACH_BOTTOM = -33'sd134217728;  //-2^27

function signed [27:0] hold28(input signed [32:0] v);
    hold28 = (v > REACH_TOP) ? REACH_TOP[27:0] : (v < REACH_BOTTOM) ? REACH_BOTTOM[27:0] : v[27:0];
endfunction

function [8:0] amount_of(input [7:0] v);
    amount_of = {1'b0, v} + {8'd0, v[7]};
endfunction

//a part's size without its sign: a for a >= 0, -a - 1 for a < 0 (so -2^17 needs 17 bits, as 2^17 - 1)
function [26:0] size_of(input signed [27:0] a);
    size_of = a[27] ? ~a[26:0] : a[26:0];
endfunction

//where the top 1 bit is, + 1 (the number of bits; 0 for 0)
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
function [4:0] bits_of(input [26:0] v);              //(the highest 1's place + 1 = the place in v moved up one bit)
    reg [5:0] t;
    begin
        t = top_one({36'd0, v, 1'b0});
        bits_of = t[4:0];
    end
endfunction

//===== Station 1: TO LAMP =====
reg signed [27:0] s1_tx, s1_ty, s1_tz;
reg s1_valid;
always @(posedge clk) if (advance) begin
    s1_tx <= hold28($signed({lamp_x[31], lamp_x}) - $signed({corner_x[31], corner_x}));
    s1_ty <= hold28($signed({lamp_y[31], lamp_y}) - $signed({corner_y[31], corner_y}));
    s1_tz <= hold28($signed({lamp_z[31], lamp_z}) - $signed({corner_z[31], corner_z}));
    s1_valid <= valid_in;
end

//===== Station 2: FIND S =====
wire [4:0] s1_bits = bits_of(size_of(s1_tx) | size_of(s1_ty) | size_of(s1_tz));
reg signed [27:0] s2_tx, s2_ty, s2_tz;
reg [3:0] s2_s;
reg s2_valid;
always @(posedge clk) if (advance) begin
    s2_tx <= s1_tx;  s2_ty <= s1_ty;  s2_tz <= s1_tz;
    s2_s <= (s1_bits > 5'd17) ? (s1_bits - 5'd17) : 4'd0;
    s2_valid <= s1_valid;
end

//===== Station 3: SHIFT (the normal arrives) =====
wire signed [27:0] s2_shx = s2_tx >>> s2_s;
wire signed [27:0] s2_shy = s2_ty >>> s2_s;
wire signed [27:0] s2_shz = s2_tz >>> s2_s;
reg signed [17:0] s3_tx, s3_ty, s3_tz;
reg signed [15:0] s3_nx, s3_ny, s3_nz;
reg [3:0] s3_s;
reg s3_valid;
always @(posedge clk) if (advance) begin
    s3_tx <= s2_shx[17:0];  s3_ty <= s2_shy[17:0];  s3_tz <= s2_shz[17:0];
    if (!keep_normal_x) s3_nx <= normal_x;
    s3_ny <= normal_y;  s3_nz <= normal_z;
    s3_s <= s2_s;
    s3_valid <= s2_valid;
end

//===== Station 4: PRODUCTS =====
reg [34:0] s4_sq_x, s4_sq_y, s4_sq_z;               //each square at most 2^34
reg signed [33:0] s4_nt_x, s4_nt_y, s4_nt_z;        //16 x 18 bits signed
reg [3:0] s4_s;
reg s4_valid;
always @(posedge clk) if (advance) begin
    s4_sq_x <= s3_tx * s3_tx;
    s4_sq_y <= s3_ty * s3_ty;
    s4_sq_z <= s3_tz * s3_tz;
    s4_nt_x <= s3_nx * s3_tx;
    s4_nt_y <= s3_ny * s3_ty;
    s4_nt_z <= s3_nz * s3_tz;
    s4_s <= s3_s;
    s4_valid <= s3_valid;
end

//===== Station 5: SUMS =====
wire [35:0] s4_sum = s4_sq_x + s4_sq_y + s4_sq_z;   //at most 3 x 2^34
reg [35:0] s5_d2s;
reg signed [35:0] s5_nl;
reg [3:0] s5_s;
reg s5_valid;
always @(posedge clk) if (advance) begin
    s5_d2s <= (s4_sum == 0) ? 36'd1 : s4_sum;
    s5_nl <= s4_nt_x + s4_nt_y + s4_nt_z;
    s5_s <= s4_s;
    s5_valid <= s4_valid;
end

//===== Stations 6 - 11: the inverse square root of d2s =====
wire [17:0] s11_y;
wire [5:0] s11_half;
wire s11_valid;
inv_sqrt17 root (.clk(clk), .advance(advance), .v(s5_d2s), .valid_in(s5_valid), .y(s11_y), .half(s11_half),
                 .valid_out(s11_valid));

//===== Station 6: TRUE D2 (for the fade); stations 7 - 11: the FADE =====
reg [55:0] s6_d2;
always @(posedge clk) if (advance)
    s6_d2 <= {20'd0, s5_d2s} << {s5_s, 1'b0};        //x 2^(2 s): at most 3 x 2^54, fits 56 bits
wire [8:0] s11_fade;
lamp_fade fade_unit (.clk(clk), .advance(advance), .valid_in(1'b0), .d2(s6_d2), .range(range), .table_which(table_which), .read_which(read_which),
                     .table_write(table_write), .table_row(table_row), .table_word(table_word),
                     .fade(s11_fade), .valid_out());

//nl rides beside the inverse square root (stations 6 - 11); the fade rides from 11 to 15
reg signed [35:0] s6_nl, s7_nl, s8_nl, s9_nl, s10_nl, s11_nl;
always @(posedge clk) if (advance) begin
    s6_nl <= s5_nl;  s7_nl <= s6_nl;  s8_nl <= s7_nl;  s9_nl <= s8_nl;  s10_nl <= s9_nl;  s11_nl <= s10_nl;
end
reg [8:0] s12_fade, s13_fade, s14_fade, s15_fade;
always @(posedge clk) if (advance) begin
    s12_fade <= s11_fade;  s13_fade <= s12_fade;  s14_fade <= s13_fade;  s15_fade <= s14_fade;
end

//===== SHINE (2026-11-18): the DIRECTION to the lamp, length 1 (see the header) =====
//ts waits 9 moves beside the inverse square root (stations 3 -> 12) in LUT memories, not 9 x 54 registers.
wire signed [17:0] s12_tx, s12_ty, s12_tz;
delay_lut #(.WIDTH(54), .DELAY(9)) wait_ts (.clk(clk), .advance(advance), .in({s3_tz, s3_ty, s3_tx}),
                                            .out({s12_tz, s12_ty, s12_tx}));
//Station 12: Y SHIFTED: y x 2^(17 - half). half is at most 17 (d2s is under 2^36), so the shift is 0 .. 17 and the
//answer fits 35 bits.
reg [34:0] s12_ys;
always @(posedge clk) if (advance)
    s12_ys <= {17'd0, s11_y} << (5'd17 - s11_half[4:0]);
//Station 13: ts x that. The shifted y is never negative (a 0 goes on top so the multiply takes it as it is).
//Each product is one whole multiply with a register after it (no chain of DSP blocks: the 2026-11-15 trap).
wire signed [53:0] s12_dx, s12_dy, s12_dz;
assign s12_dx = s12_tx * $signed({1'b0, s12_ys});
assign s12_dy = s12_ty * $signed({1'b0, s12_ys});
assign s12_dz = s12_tz * $signed({1'b0, s12_ys});
reg signed [53:0] s13_dx, s13_dy, s13_dz;
always @(posedge clk) if (advance) begin
    s13_dx <= s12_dx;  s13_dy <= s12_dy;  s13_dz <= s12_dz;
end
//the direction = the product / 2^20: just its bits 35 - 20, no logic. It is 1.0 at the most plus rounding (16,385
//was the largest of 400,000 tried), so it fits 16 bits without being held (shine_model.py's change 4: the hold
//was about 75 logic cells for one part in 16,384).
assign direction_x = s13_dx[35:20];
assign direction_y = s13_dy[35:20];
assign direction_z = s13_dz[35:20];

//===== Station 12: SCALE NL (nl >> half: its size follows the distance's, as y's does inversely) =====
reg signed [35:0] s12_nls;
reg [17:0] s12_y;
reg s12_valid;
always @(posedge clk) if (advance) begin
    s12_nls <= s11_nl >>> s11_half;
    s12_y <= s11_y;
    s12_valid <= s11_valid;
end

//===== Station 13: TIMES Y =====
reg signed [54:0] s13_product;
reg s13_valid;
always @(posedge clk) if (advance) begin
    s13_product <= s12_nls * $signed({1'b0, s12_y});
    s13_valid <= s12_valid;
end

//===== Station 14: FACING =====
wire signed [54:0] s13_shifted = s13_product >>> 17;
reg [14:0] s14_facing;
reg s14_round;                           //(shine, 2026-11-18) the bit just under the facing (0 when the facing is held)
reg s14_valid;
assign facing = s14_facing;
assign facing_round = s14_round;
always @(posedge clk) if (advance) begin
    s14_facing <= (s13_shifted < 0) ? 15'd0 : (s13_shifted > 55'sd16384) ? 15'd16384 : s13_shifted[14:0];
    s14_round <= s13_product[16] && !(s13_shifted < 0) && !(s13_shifted >= 55'sd16384);
    s14_valid <= s13_valid;
end

//===== Station 15: COLOURED =====
wire [23:0] s14_cr;
wire [23:0] s14_cg;
wire [23:0] s14_cb;
// (2026-11-20) The colour's amount (c + c[7]) is worked out on KEPT wires, ahead of the multiply. Before, Gowin folded
// that add into the multiplier block itself (its "pre-adder"): these three were the only multiplier blocks in the GPU
// built that way, with no clock. On the board, in the transparency builds (BL_r0rep, BL_r2rep, both layouts the
// same), the RED product came out as 0: the lamp gave no red light (143,242 pixels of the shiny sphere), while
// Gowin's netlist simulated right. The numbers are the same as before; only what Gowin builds changes.
wire [8:0] s14_amount_r /* synthesis syn_keep = 1 */;
wire [8:0] s14_amount_g /* synthesis syn_keep = 1 */;
wire [8:0] s14_amount_b /* synthesis syn_keep = 1 */;
//(2026-12-04) the add now happens before this part, into registers: H15's worst GPU path was a register -> this
//9-bit add (6 steps) -> the multiplier -> the next multiplier (-0.865 ns). Now: a register -> a pick -> the multiplier.
assign s14_amount_r = lamp_amount[26:18];
assign s14_amount_g = lamp_amount[17:9];
assign s14_amount_b = lamp_amount[8:0];
assign s14_cr = s14_amount_r * s14_facing;
assign s14_cg = s14_amount_g * s14_facing;
assign s14_cb = s14_amount_b * s14_facing;
reg [23:0] s15_cr, s15_cg, s15_cb;
reg s15_valid;
always @(posedge clk) if (advance) begin
    s15_cr <= s14_cr;  s15_cg <= s14_cg;  s15_cb <= s14_cb;
    s15_valid <= s14_valid;
end

//===== Station 16: FADED (colour x facing x fade: ONE 24 x 9-bit multiply on a DSP block) =====
// (2026-11-15) This was two pieces (x the fade's low 5 bits, x its high 4 bits, added at station 17 with the high one
// shifted up 5). Gowin chained the two DSP blocks through their cascade wire and DROPPED THE 5-BIT SHIFT (it added
// high + low and took the answer 3 bits down instead of 8), so lamps with a fade under 32 came out 32 times too bright
// on the board. Found by Gowin's netlist of this part alone failing lamp_light3_tb. The pieces only existed for logic
// timing; on a DSP block the whole multiply fits, so there is no chain to get wrong.
wire [32:0] s15_fr;
wire [32:0] s15_fg;
wire [32:0] s15_fb;
assign s15_fr = s15_cr * s15_fade;
assign s15_fg = s15_cg * s15_fade;
assign s15_fb = s15_cb * s15_fade;
reg [32:0] s16_fr, s16_fg, s16_fb;
reg s16_valid;
always @(posedge clk) if (advance) begin
    s16_fr <= s15_fr;  s16_fg <= s15_fg;  s16_fb <= s15_fb;
    s16_valid <= s15_valid;
end

//(shine, 2026-11-18) the fade rides three stations more: the highlight is multiplied by it later than the light is
reg [8:0] s16_fade, s17_fade, s18_fade;
assign fade_late = s18_fade;
always @(posedge clk) if (advance) begin
    s16_fade <= s15_fade;  s17_fade <= s16_fade;  s18_fade <= s17_fade;
end

//===== Station 17: / 256 (the lamp amounts) =====
always @(posedge clk) if (advance) begin
    amount_red <= s16_fr[30:8];
    amount_green <= s16_fg[30:8];
    amount_blue <= s16_fb[30:8];
    valid_out <= s16_valid;
end

endmodule
