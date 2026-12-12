// quad_texels.v (textures step 6, 2026-11-17)
// FROM A QUAD'S 4 x (u, v) TO ITS TEXELS AND ITS BLOCKS. The raster's texture lane (texture_coords.v) gives each
// drawn quad 4 pixels' u and v and a mipmap level; this turns them, ONCE, into what the rest of the texture path
// uses: the texels each pixel blends and their weights (carried in the big queue to the texture unit), and the block
// columns and rows the quad touches (for the probe). The same numbers as test/texture/tex_quad_texels.py.
//
// 4 STATIONS (a quad may come every clock):
//     1     LEVEL   the level limited to the texture's last one: min(level, max(log2w, log2h))
//                   (2026-12-11) shadow texels (format 3): level 0 always (no mipmaps) and the slot's low 4 bits
//                   (the rank) taken off: the 16 slots of a group are ONE texture for the probe and the cache;
//                   a SHARED shadow quad (share) gets pixel 0's u and v on all 4 pixels: one sample of 2 x 2 texels
//     2, 3  AXES    8 x texel_axis.v: each pixel's x0, x1, weight from u and y0, y1, weight from v (the edge rules)
//     4     BLOCKS  the quad's 8 x values are in at most 2 block columns (a block = 4 texels): bx0 = pixel 0's x0's
//                   column, bx1 = the first different one (bx0 again if there is none); the same for the rows.
//                   "wide" = 1 if there are more than 2 (the probe would miss a block): the mipmap level keeps a
//                   quad within about 2 texels each way, so real triangles never do this; it is counted as an error.

module quad_texels (
    input wire clk,
    input wire valid,
    input wire [7:0] slot,                   //rides along
    input wire [3:0] level,                  //the raster's level (0 .. 15)
    input wire [87:0] u, v,                  //pixel i's u and v at bits 22 x i (signed, 1/256 texel of level 0)
    input wire [3:0] log2w, log2h,           //the texture's description
    input wire [1:0] rule_u, rule_v,         //0 repeat, 1 clamp, 2 mirror
    input wire bilinear,
    //1 = the texture is shadow texels (format 3)
    input wire shadow,
    //1 = a minified shadow quad: all 4 pixels take pixel 0's u and v
    input wire share,
    output reg out_valid = 1'b0,
    output reg [7:0] out_slot,
    output reg [3:0] out_level,              //the level read
    output reg [39:0] x0, x1, y0, y1,        //pixel i's texel columns and rows at bits 10 x i
    output reg [19:0] wx, wy,                //pixel i's weights toward x1 / y1 at bits 5 x i (0 .. 31 of 32)
    output reg [7:0] bx0, bx1, by0, by1,     //the quad's block columns and rows
    output reg wide                          //more than 2 block columns or rows
);

//===== Station 1: LEVEL =====
wire [3:0] last_level = (log2w > log2h) ? log2w : log2h;
reg s1_valid = 1'b0;
reg [7:0] s1_slot;
reg [3:0] s1_level;
reg [87:0] s1_u, s1_v;
reg [3:0] s1_log2w, s1_log2h;
reg [1:0] s1_rule_u, s1_rule_v;
reg s1_bilinear;
always @(posedge clk) begin
    s1_valid <= valid;
    s1_slot <= shadow ? {slot[7:4], 4'b0000} : slot;
    s1_level <= shadow ? 4'd0 : ((level > last_level) ? last_level : level);
    //a shared shadow quad: pixel 0's u and v on all 4 pixels
    //not the quad center: that needs two 23-bit adders and only moves the sample by half a screen pixel
    s1_u <= share ? {4{u[21:0]}} : u;
    s1_v <= share ? {4{v[21:0]}} : v;
    s1_log2w <= log2w;  s1_log2h <= log2h;
    s1_rule_u <= rule_u;  s1_rule_v <= rule_v;
    s1_bilinear <= bilinear;
end

//===== Stations 2, 3: AXES =====
wire [39:0] a_x0, a_x1, a_y0, a_y1;
wire [19:0] a_wx, a_wy;
genvar i;
generate
    for (i = 0; i < 4; i = i + 1) begin : pixel
        texel_axis across (
            .clk(clk), .place(s1_u[22 * i +: 22]), .level(s1_level), .log2_size(s1_log2w), .rule(s1_rule_u),
            .bilinear(s1_bilinear), .first(a_x0[10 * i +: 10]), .second(a_x1[10 * i +: 10]), .weight(a_wx[5 * i +: 5])
        );
        texel_axis down (
            .clk(clk), .place(s1_v[22 * i +: 22]), .level(s1_level), .log2_size(s1_log2h), .rule(s1_rule_v),
            .bilinear(s1_bilinear), .first(a_y0[10 * i +: 10]), .second(a_y1[10 * i +: 10]), .weight(a_wy[5 * i +: 5])
        );
    end
endgenerate
reg s2_valid = 1'b0, s3_valid = 1'b0;
reg [7:0] s2_slot, s3_slot;
reg [3:0] s2_level, s3_level;
always @(posedge clk) begin
    s2_valid <= s1_valid;  s3_valid <= s2_valid;
    s2_slot <= s1_slot;    s3_slot <= s2_slot;
    s2_level <= s1_level;  s3_level <= s2_level;
end

//===== Station 4: BLOCKS =====
//the 8 values' block columns in the order: pixel 0's x0, x1, pixel 1's x0, x1, ...; -> {wide, the other, the first}
//(2026-12-04, fix H) the same answer as one value after another, but every comparison at once:
//"more" = two values that both differ from the first AND from each other (then there are 3+ columns);
//"other" = the first value that differs from the first (a pick in order, no chain through "found")
function [16:0] blocks_of(input [39:0] first, input [39:0] second);
    reg [7:0] b [0:7];
    reg [7:0] other;
    reg [7:0] differs;
    reg more;
    integer j, k;
    begin
        for (k = 0; k < 4; k = k + 1) begin
            b[2 * k] = first[10 * k + 2 +: 8];
            b[2 * k + 1] = second[10 * k + 2 +: 8];
        end
        for (k = 0; k < 8; k = k + 1)
            differs[k] = (b[k] != b[0]);
        more = 1'b0;
        for (j = 1; j < 8; j = j + 1)
            for (k = j + 1; k < 8; k = k + 1)
                if (differs[j] && differs[k] && b[j] != b[k]) more = 1'b1;
        other = b[0];
        for (k = 7; k >= 1; k = k - 1)
            if (differs[k]) other = b[k];
        blocks_of = {more, other, b[0]};
    end
endfunction
wire [16:0] columns = blocks_of(a_x0, a_x1);
wire [16:0] rows = blocks_of(a_y0, a_y1);

always @(posedge clk) begin
    out_valid <= s3_valid;
    out_slot <= s3_slot;
    out_level <= s3_level;
    x0 <= a_x0;  x1 <= a_x1;  y0 <= a_y0;  y1 <= a_y1;
    wx <= a_wx;  wy <= a_wy;
    bx0 <= columns[7:0];   bx1 <= columns[15:8];
    by0 <= rows[7:0];      by1 <= rows[15:8];
    wide <= columns[16] || rows[16];
end

endmodule
