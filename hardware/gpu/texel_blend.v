// texel_blend.v (textures step 7; THE SMALL VERSION, 2026-11-17)
// ONE PIXEL'S TEXTURE COLOUR: its 4 texels blended by the two weights, times the pixel's own colour, with the cutout
// test. The texture unit has 4 of these (a quad's 4 pixels). The same numbers as test/texture/tex_blend.py.
//
// WHY SMALL: the first version blended 8-bit channels with 5-bit weights and multiplied by the colour in DSP blocks:
// 1,734 logic cells and 4 DSP blocks a pixel. The chip did not route with it (build MJ). A 16-bit texel has at most
// 6 bits a channel, so the blend works on 6 bits; the weights' top 3 bits (8 steps between texels); every multiply
// is by 3 or 7 bits: a few adders in logic, no DSP block.
//
// THE WEIGHTS ARE ROUNDED (2026-11-18): w = (the 5-bit weight + 2) / 4 = 0 .. 8, where 8 = the far texel exactly.
// They were CUT to their top 3 bits (0 .. 7): a pixel that lands exactly on a texel's centre (art drawn 1 texel a
// pixel) has the weight 0 or, when its u is a hair under, 31: cut, that was 7/8 of the right texel + 1/8 of its
// neighbour: a ghost of the neighbour (up to 1/8 of the contrast; tex_audit.py). Rounded, 31 gives 8: the texel itself.
// The blend with w = 8: every pick takes the far texel (one more input on each pick's choice).
//
// 4 STATIONS (a pixel may come every clock):
//   1  CHANNELS  each texel's channels as 6 bits: 5 bits v -> {v, v[4]}, 6 bits as they are, 4 bits -> {v, v[3:2]};
//                565: alpha 63; 1555: alpha 63 or 0
//                (2026-12-11) format 3 = SHADOW TEXELS: coverage 15 - 12, the caster's rank 11 - 8; alpha = the
//                coverage if the caster's rank is below the triangle's, else 0; red, green, blue 0
//   2  ACROSS    each channel: top = t00 x 8 + (t10 - t00) x wx,  bottom = t01 x 8 + (t11 - t01) x wx   (wx: 0 .. 8)
//   3  DOWN      value = (top x 8 + (bottom - top) x wy + 32) >> 6;  keep = not (cutout and alpha < 32)
//   4  COLOUR    each channel x the pixel's colour as an amount 0 .. 64 ((c + (c >> 7) + 2) >> 2):
//                (value x amount + 32) >> 6; or the value as it is ("texture only"); then 6 bits -> 8: {v, v[5:4]}
//
// REFLECTIONS (2026-11-20; test/reflect/reflect_model.py's combine_add, the user's choice: ADD, one pass): a pixel of
// a REFLECTIVE triangle ("reflect" = 1, 2, 3: the strength 32, 64, 128 of 255, from its slot's description) reads
// the surroundings picture, and at station 4 its red, green, blue are
//     the colour (the corner's lit colour) + the texel x the strength, each at most 255
// The strength's amount (0 .. 64) is 8, 16 or 32: a power of 2, so "the texel x the strength" is the value shifted
// left 3, 4 or 5 (no multiply): (value x 2^(2 + reflect) + 32) >> 6, then 6 bits -> 8. The colour has to reach
// station 4 as it is (8 bits a channel), not as an amount: stations 1 - 3 carry red, green, blue in 8 bits (the
// amount, 7 bits, with a 0 on top for any other pixel). Alpha is as for any texture (the texel's alpha x the
// colour's). "reflect" = 0: every number exactly as before.

module texel_blend (
    input wire clk,
    input wire [15:0] t00, t10, t01, t11,    //the texels at (x0, y0), (x1, y0), (x0, y1), (x1, y1)
    input wire [4:0] wx, wy,                 //the weights toward x1, y1 (0 .. 31 of 32: rounded to 0 .. 8 of 8)
    input wire [1:0] format,                 //0 = RGB 565, 1 = ARGB 1555, 2 = ARGB 4444, 3 = shadow texels
    //the triangle's rank: the low 4 bits of its slot number (only format 3 uses it)
    //not named priority: that is a SystemVerilog word
    input wire [3:0] rank,
    input wire [31:0] colour,                //the pixel's own colour 0xAARRGGBB
    input wire texture_only,
    input wire cutout,
    input wire [1:0] reflect,                //(2026-11-20) 0 = a texture; 1 / 2 / 3 = a reflection added at 32 / 64 / 128
    output reg keep,                         //0 = the pixel is not written
    output reg [31:0] out                    //0xAARRGGBB
);

//===== Station 1: CHANNELS (6 bits each) =====
function [5:0] five(input [4:0] v);  five = {v, v[4]};    endfunction
function [5:0] four(input [3:0] v);  four = {v, v[3:2]};  endfunction

//-> {alpha, r, g, b}
function [23:0] channels(input [15:0] t, input [1:0] f, input [3:0] p);
    begin
        case (f)
            2'd0:    channels = {6'd63, five(t[15:11]), t[10:5], five(t[4:0])};
            2'd1:    channels = {{6{t[15]}}, five(t[14:10]), five(t[9:5]), five(t[4:0])};
            2'd2:    channels = {four(t[15:12]), four(t[11:8]), four(t[7:4]), four(t[3:0])};
            //shadow texels: the coverage only where the caster is nearer the sun than the triangle
            default: channels = {((t[11:8] < p) ? four(t[15:12]) : 6'd0), 18'd0};
        endcase
    end
endfunction

//a x (8 - w) + b x w without a multiplier: each bit of w picks b or a; w = 8 (w[3]; then its other bits are 0):
//every pick takes b, the lone a too: b x 8
function [8:0] lerp6(input [5:0] a, input [5:0] b, input [3:0] w);
    lerp6 = {3'd0, (w[3] ? b : a)} + {3'd0, ((w[0] | w[3]) ? b : a)} + {2'd0, ((w[1] | w[3]) ? b : a), 1'b0}
            + {1'd0, ((w[2] | w[3]) ? b : a), 2'b00};
endfunction
function [12:0] lerp9(input [8:0] a, input [8:0] b, input [3:0] w);
    lerp9 = {4'd0, (w[3] ? b : a)} + {4'd0, ((w[0] | w[3]) ? b : a)} + {3'd0, ((w[1] | w[3]) ? b : a), 1'b0}
            + {2'd0, ((w[2] | w[3]) ? b : a), 2'b00};
endfunction
//a 5-bit weight (0 .. 31 of 32) rounded to eighths: 0 .. 8
function [3:0] eighths(input [4:0] w);
    reg [5:0] sum;
    begin
        sum = {1'b0, w} + 6'd2;
        eighths = sum[5:2];
    end
endfunction

//the colour's channel as an amount 0 .. 64
function [6:0] amount_of(input [7:0] c);
    reg [8:0] sum;
    begin
        sum = {1'b0, c} + {8'd0, c[7]} + 9'd2;
        amount_of = sum[8:2];
    end
endfunction

reg [23:0] s1_a, s1_b, s1_c, s1_d;       //t00, t10, t01, t11 as {alpha, r, g, b}
reg [3:0] s1_wx, s1_wy;                  //0 .. 8
reg [27:0] s1_amounts;                   //the colour's 4 channels as amounts (7 bits each)
reg [23:0] s1_lit;                       //(2026-11-20) red, green, blue: the colour itself for a reflection, else the
                                         //  amount (7 bits, a 0 on top): what station 4 reads (bits 8 k: k = 0 blue)
reg s1_only, s1_cutout;
reg [1:0] s1_reflect;
always @(posedge clk) begin
    s1_a <= channels(t00, format, rank);
    s1_b <= channels(t10, format, rank);
    s1_c <= channels(t01, format, rank);
    s1_d <= channels(t11, format, rank);
    s1_wx <= eighths(wx);  s1_wy <= eighths(wy);
    s1_amounts <= {amount_of(colour[31:24]), amount_of(colour[23:16]), amount_of(colour[15:8]), amount_of(colour[7:0])};
    s1_lit <= (reflect != 2'd0) ? colour[23:0]
                                : {1'b0, amount_of(colour[23:16]), 1'b0, amount_of(colour[15:8]), 1'b0, amount_of(colour[7:0])};
    s1_only <= texture_only;
    s1_cutout <= cutout;
    s1_reflect <= reflect;
end

//===== Stations 2 - 4, for each channel (k = 0 blue .. 3 alpha) =====
reg [3:0] s2_wy;
reg [27:0] s2_amounts, s3_amounts;
reg [23:0] s2_lit, s3_lit;
reg [1:0] s2_reflect, s3_reflect;
reg s2_only, s2_cutout, s3_only, s3_keep;
wire [23:0] coloured;                    //station 4's values (6 bits each), before the register
wire [31:0] finished;                    //(2026-11-20) station 4's answer, 8 bits a channel

genvar k;
generate
    for (k = 0; k < 4; k = k + 1) begin : channel
        wire [5:0] a = s1_a[6 * k +: 6];
        wire [5:0] b = s1_b[6 * k +: 6];
        wire [5:0] c = s1_c[6 * k +: 6];
        wire [5:0] d = s1_d[6 * k +: 6];
        //ACROSS: a x (8 - wx) + b x wx, by hand (2026-11-17: Gowin's own small multipliers came out a third bigger):
        //the weight's 3 bits each pick b or a: a + (wx[0] ? b : a) + 2 x (wx[1] ? b : a) + 4 x (wx[2] ? b : a)
        //(the picks' weights are 1 + 2 + 4 = 7, + the one a = 8). 0 .. 504 (9 bits).
        wire [8:0] top_now    = lerp6(a, b, s1_wx);
        wire [8:0] bottom_now = lerp6(c, d, s1_wx);
        reg [8:0] top, bottom;
        always @(posedge clk) begin
            top <= top_now;
            bottom <= bottom_now;
        end
        //DOWN: the same with the two 9-bit values and wy: top x (8 - wy) + bottom x wy; + a half, / 64
        wire [12:0] sum = lerp9(top, bottom, s2_wy) + 13'd32;
        reg [5:0] value;
        always @(posedge clk) value <= sum[11:6];
        //COLOUR: x the amount (0 .. 64), + a half, / 64  (red, green, blue: the amount from s3_lit, the same number)
        wire [6:0] amount = (k == 3) ? s3_amounts[27:21] : s3_lit[8 * (k % 3) +: 7];
        wire [12:0] times_amount /* synthesis syn_dspstyle = "logic" */;
        assign times_amount = value * amount;
        wire [12:0] product = times_amount + 13'd32;
        assign coloured[6 * k +: 6] = s3_only ? value : product[11:6];
        //(2026-11-20) REFLECTION: the colour + (the value x 2^(2 + reflect) + 32) / 64 (6 -> 8 bits), at most 255
        wire [11:0] shifted = {6'd0, value} << (3'd2 + {1'b0, s3_reflect});
        wire [11:0] reflected = shifted + 12'd32;
        wire [5:0] added6 = reflected[11:6];
        wire [8:0] with_lit = {1'b0, s3_lit[8 * (k % 3) +: 8]} + {1'b0, added6, added6[5:4]};
        assign finished[8 * k +: 8] = (k != 3 && s3_reflect != 2'd0) ? (with_lit[8] ? 8'd255 : with_lit[7:0])
                                                                   : {coloured[6 * k +: 6], coloured[6 * k + 4 +: 2]};
    end
endgenerate

wire [5:0] alpha_now = channel[3].sum[11:6];
integer j;
always @(posedge clk) begin
    s2_wy <= s1_wy;
    s2_amounts <= s1_amounts;  s3_amounts <= s2_amounts;
    s2_lit <= s1_lit;          s3_lit <= s2_lit;
    s2_reflect <= s1_reflect;  s3_reflect <= s2_reflect;
    s2_only <= s1_only;        s3_only <= s2_only;
    s2_cutout <= s1_cutout;
    s3_keep <= !(s2_cutout && (alpha_now < 6'd32));
    keep <= s3_keep;
    out <= finished;                                     //(6 bits -> 8, or the reflection's sum: see "finished")
end

endmodule
