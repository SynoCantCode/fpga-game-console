// texel_axis.v (textures step 6, 2026-11-16)
// ONE AXIS of "which texels does this pixel read?": from a pixel's place along the texture (u, or v) to the two
// texels it blends along that axis and the weight between them. The texture unit and the cache's probe each use one
// of these per pixel per axis. The same operations as test/texture/tex_address.py's axis(), which the test compares
// with bit for bit.
//
// IN:  place     the pixel's u (or v): signed 22 bits, 1/256 texel of LEVEL 0 (texture_coords.v's output)
//      level     the mipmap level being read, ALREADY limited to the texture's last level (0 .. 10)
//      log2_size log2 of the texture's width (or height) at level 0 (3 .. 10)
//      rule      what happens past the texture's edge: 0 REPEAT, 1 CLAMP, 2 MIRROR
//      bilinear  1 = blend two texels; 0 = the nearest one
// OUT (2 clocks later):
//      first, second   the two texels' positions along this axis at that level (0 .. 1,023)
//      weight          how far toward "second": 0 .. 31 of 32
//
// TWO STATIONS:
//   1  to the level's own texels: place >> level (still 1/256 texel; the shift keeps the sign). The level's size:
//      log2 = log2_size - level, not under 0 (a level is never narrower than 1 texel)
//   2  bilinear: half a texel back (- 128: a texel's centre is at its middle), then the whole part = the first
//      texel, bits 7 .. 3 of the rest = the weight; the second texel = the first + 1.   nearest: the whole part.
//      Then the EDGE RULE on each of the two, on its own:
//        REPEAT  keep the low bits (the size is a power of two)
//        CLAMP   under 0 -> 0;  past the last -> the last
//        MIRROR  keep the low bits; if the bit just above them is 1 (an odd repeat), turn them over

module texel_axis (
    input wire clk,
    input wire signed [21:0] place,
    input wire [3:0] level,
    input wire [3:0] log2_size,
    input wire [1:0] rule,
    input wire bilinear,
    output reg [9:0] first,
    output reg [9:0] second,
    output reg [4:0] weight
);

localparam REPEAT = 2'd0, CLAMP = 2'd1, MIRROR = 2'd2;

//===== Station 1: to the level's own texels =====
reg signed [21:0] s1_place;
reg [3:0] s1_log2;                       //the level's size along this axis
reg [1:0] s1_rule;
reg s1_bilinear;
always @(posedge clk) begin
    s1_place <= place >>> level;
    s1_log2 <= (log2_size > level) ? (log2_size - level) : 4'd0;
    s1_rule <= rule;
    s1_bilinear <= bilinear;
end

//===== Station 2: the two texels, the weight, the edge rule =====
//a texel number (signed: it can be left of 0 or past the end) into 0 .. size - 1
function [9:0] at_edge(input signed [14:0] x, input [3:0] log2, input [1:0] how);
    reg [14:0] wide_mask;                //size - 1 (15 bits wide: for "is x past the texture's end")
    reg [9:0] mask;                      //size - 1: the low log2 bits set
    reg [9:0] low;
    reg above;                           //the bit just above the low bits: 1 = an odd repeat
    reg past;                            //x (not negative) has a bit set above the low bits: it is past the end
    begin
        //(2026-11-17: without a shifter. It was "moved = x >>> log2", a 15-bit shift by a variable amount, used
        // only for its lowest bit and for "is it 0": the lowest bit of x >>> log2 is x's bit number log2, and it is
        // 0 exactly when x has no bit set above the low log2 bits. And mask - low, with low inside mask, is just
        // the mask's bits that low does not have: no subtraction. The same answers: texel_axis_tb.)
        wide_mask = (15'd1 << log2) - 15'd1;
        mask = wide_mask[9:0];
        low = x[9:0] & mask;
        above = x[log2];
        past = |(x & ~wide_mask);
        case (how)
            CLAMP:   at_edge = x[14] ? 10'd0 : past ? mask : low;
            MIRROR:  at_edge = above ? (mask & ~low) : low;
            default: at_edge = low;
        endcase
    end
endfunction

//(one bit wider than the place: the most negative place - 128 must not wrap around)
wire signed [22:0] s1_back = $signed({s1_place[21], s1_place}) - 23'sd128;      //half a texel back
wire signed [14:0] s1_first = s1_bilinear ? s1_back[22:8] : {s1_place[21], s1_place[21:8]};
//(2026-12-05, fix O) the second texel = the first + 1 = the whole part of (place - 128) + 1 = the whole part of
//(place + 128): made by an adder of its OWN from the place, beside the first one's. Before, the + 1 came after the
//- 128 (a subtract, then a row of single steps, then the edge rule: 13 - 15 steps, -0.40 ns in H21 and slow in H16,
//H18 - H20). The same bits: test/second_texel_equal_tb.v. (a kept wire: so it stays its own adder)
wire signed [22:0] s1_ahead /* synthesis syn_keep = 1 */;
assign s1_ahead = $signed({s1_place[21], s1_place}) + 23'sd128;                 //half a texel on
wire signed [14:0] s1_second = s1_bilinear ? s1_ahead[22:8] : s1_first;
always @(posedge clk) begin
    first <= at_edge(s1_first, s1_log2, s1_rule);
    second <= at_edge(s1_second, s1_log2, s1_rule);
    weight <= s1_bilinear ? s1_back[7:3] : 5'd0;
end

endmodule
