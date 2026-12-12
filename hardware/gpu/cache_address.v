// cache_address.v (textures step 6, 2026-11-16)
// For ONE 4 x 4-texel BLOCK of a texture's mipmap level: where it sits in the texture cache, what its tag is, and
// which DDR3 burst holds it. The cache's probe asks this for each block a quad needs (at most 4). The same numbers as
// test/texture/tex_cache.py (place_of, tag_of, burst_of), which the test compares with bit for bit.
//
// IN:  slot (which texture), level (the mipmap level, already limited to the texture's last one),
//      log2w, log2h and start (from the slot's description: the texture's size and its first burst in DDR3),
//      bx, by (the block: texel x >> 2, texel y >> 2, at that level)
// OUT (2 clocks later):
//      place   the ONE place of the cache's 1,024 this block may sit in: {down 5 bits, across 5 bits}
//                  across = (bx + 5 x mix) mod 32,  down = (by + 11 x mix) mod 32,  mix = 7 x slot + 3 x level
//              (mix: so two small textures, or two levels of one, don't fight over the same places)
//      tag     what the tag memory holds for a place that has this block: {slot 8, level 4, by's upper 3, bx's upper 3}
//      burst   the block's burst in DDR3 = start + the level's start + its number inside the level:
//                  the level's start = 2 S - (2 S >> level),  S = 64 x (level 0's groups across x down)
//                  inside the level  = 64 x (group row x groups across + group column) + 8 x (by & 7) + (bx & 7)
//              (a group = 8 x 8 blocks; the numbers of groups are powers of two, so "x" here is a shift and the
//               pieces sit side by side: the only real adding is the last line)
//
// TWO STATIONS: 1 the place, the tag, the level's start and the number inside the level; 2 the burst's sum.

module cache_address (
    input wire clk,
    input wire [7:0] slot,
    input wire [3:0] level,
    input wire [3:0] log2w, log2h,
    input wire [24:0] start,
    input wire [7:0] bx, by,
    output reg [9:0] place,
    output reg [17:0] tag,
    output reg [24:0] burst
);

//===== Station 1 =====
//mix = 7 x slot + 3 x level, only its low 5 bits matter (the places are 32 x 32)
wire [4:0] seven_slots = {slot[1:0], 3'b000} - slot[4:0];             //8 x slot - slot
wire [4:0] three_levels = {level[3:0], 1'b0} + {1'b0, level};         //2 x level + level
wire [4:0] mix = seven_slots + three_levels;
wire [4:0] five_mix = {mix[2:0], 2'b00} + mix;                        //4 x mix + mix
wire [4:0] eleven_mix = {mix[1:0], 3'b000} + {mix[3:0], 1'b0} + mix;  //8 x mix + 2 x mix + mix
//the groups (8 x 8 blocks = 32 x 32 texels): log2 of how many across / down at level 0, and across at this level
wire [2:0] groups_across0 = (log2w > 4'd5) ? (log2w - 4'd5) : 3'd0;
wire [2:0] groups_down0 = (log2h > 4'd5) ? (log2h - 4'd5) : 3'd0;
wire [4:0] level_and_5 = {1'b0, level} + 5'd5;
wire [2:0] groups_across = ({1'b0, log2w} > level_and_5) ? ({1'b0, log2w} - level_and_5) : 3'd0;
wire [3:0] groups_both0 = {1'b0, groups_across0} + {1'b0, groups_down0};      //(0 .. 10: 4 bits)
wire [17:0] twice_room = 18'd128 << groups_both0;                     //2 S
wire [9:0] group_number = ({5'd0, by[7:3]} << groups_across) | {5'd0, bx[7:3]};

reg [24:0] s1_start;
reg [17:0] s1_level_start;
reg [15:0] s1_inside;
reg [9:0] s1_place;
reg [17:0] s1_tag;
always @(posedge clk) begin
    s1_place <= {by[4:0] + eleven_mix, bx[4:0] + five_mix};
    s1_tag <= {slot, level, by[7:5], bx[7:5]};
    s1_start <= start;
    s1_level_start <= twice_room - (twice_room >> level);
    s1_inside <= {group_number, by[2:0], bx[2:0]};
end

//===== Station 2 =====
always @(posedge clk) begin
    place <= s1_place;
    tag <= s1_tag;
    burst <= s1_start + {7'd0, s1_level_start} + {9'd0, s1_inside};
end

endmodule
