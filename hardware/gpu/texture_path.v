// texture_path.v (textures steps 6 + 7 joined, 2026-11-17; simulation only so far, not wired into the back half)
// THE TEXTURE PATH: everything between the raster's colour lane and the colour write into tile memory.
// Every drawn quad goes through it, textured or not, IN ORDER (a later triangle's colour must land after an earlier
// one's). A textured quad comes out with each pixel's colour = its blended texels x its own colour (texel_blend.v);
// an untextured one comes out as it went in.
//
//   quad ─► quad_texels (4 stations): the texels each pixel blends, the weights, the quad's block columns / rows
//        ─► probe (2 stations to the count): which blocks are not in the cache -> bursts asked for (cache_fill.v)
//        ─► THE QUEUE (512 quads, block RAM): the quad waits here with its texel addresses, weights, colours and
//           c = the count of tag questions so far (its own included)
//        ─► when "done" (cache_fill.v) has reached its c, and no fill is using the cache: 16 texels read
//           (cache_texels.v, 3 stations) ─► 4 x texel_blend (4 stations) ─► out
//
// THE MEMORY DOOR (req_*, rd_*): bursts of 16 texels, asked for in order, answered in the order asked.
// PAUSE: "pause" = 1 asks the raster's walker to stop handing over quads (the queue or the probe's line is nearly
// full). Quads already on their way (a few tens) still fit.
// EMPTY: "empty" = 1 for a clock at the start of a frame, when "idle" = 1: the cache's tags are emptied.
// ERRORS: "wide" = 1 for a clock when a textured quad's texels are in more than 2 block columns or rows (the probe
// would miss a block; the mipmap level makes sure real triangles don't): for the GPU's error count.
//
// THE FOG (2026-11-18): the fog must come AFTER the texture (it was blended into the quad's colour before the texture
// multiplied it: a far textured floor came out dark instead of the fog colour, a "texture only" slot was never
// fogged). Now a textured quad's "colour" is only made dimmer by the fog (fog.v, THE SPLIT) and "fog_term" is the
// fog's own part: it rides with the quad and is ADDED to each pixel's red, green, blue after the blend, stopped at
// 255. A "texture only" slot's texture is multiplied by the grey "fog_grey" (255 when there is no fog: the texture
// itself, as before) instead of being passed untouched: so it is fogged too.
//
// THE DESCRIPTION is the slot's 44 bits (texture_slots.v): start 24 - 0, log2w 28 - 25, log2h 32 - 29, format
// 34 - 33, bilinear 35, edge rule u 37 - 36, v 39 - 38, texture only 40, cutout 41, (2026-11-20) reflection 43 - 42:
// it rides with the quad to the blend (texel_blend.v: the picture ADDED to the colour, for a reflective triangle).

module texture_path #(
    parameter SLOTS = 8,                     //sample slots per quad: 4 pixels x 2 samples
    parameter BLEND_GAP = 0                  //(2026-11-19) 1 = a MIXED quad (blend mode not 0) is never taken on the
                                             //clock right after a quad with the same number: it waits one clock at the
                                             //queue's front (THE GAP, below). For blend.v built with DIRECT = 0.
) (
    input wire clk,
    input wire empty,

    //===== A drawn quad from the raster =====
    input wire valid,
    input wire [9:0] quad,                   //which quad of the tile
    input wire [SLOTS-1:0] mask,             //which of its sample slots are drawn
    input wire [31:0] colour,                //the quad's one colour 0xAARRGGBB (all 4 pixels have it: 2026-11-17)
    input wire [23:0] fog_term,              //(2026-11-18) the fog's own part 0xRRGGBB, added after the texture
    input wire [7:0] fog_grey,               //(2026-11-18) what a "texture only" slot's texture is multiplied by
    input wire [1:0] blend,                  //(2026-11-19) the quad's blend mode: it only rides along (blend.v uses it)
    input wire textured,
    input wire [7:0] slot,
    input wire [43:0] description,           //the slot's (only looked at if textured)
    input wire [3:0] level,
    input wire [87:0] u, v,                  //pixel i's u and v at bits 22 x i
    output reg pause = 1'b0,

    //===== The memory door =====
    output wire req_valid,
    output wire [24:0] req_burst,
    input wire req_grant,
    input wire rd_valid,
    input wire [255:0] rd_data,

    //===== The colour write =====
    output reg out_valid = 1'b0,
    output reg [9:0] out_quad,
    output reg [SLOTS-1:0] out_mask,         //the mask, less the slots of pixels the cutout dropped
    output reg [127:0] out_colours,
    output reg [1:0] out_blend,              //(2026-11-19) the quad's blend mode, as it came in

    output reg wide = 1'b0,
    output wire idle
);

//(2026-12-11) SHADOW TEXELS (format 3) have one level (level 0). A shadow quad whose level is 1 or more is SHARED:
//its 4 pixels take one sample (pixel 0's) in quad_texels.v so it reads 2 x 2 texels and is never wide
wire shadow = (description[34:33] == 2'd3);
wire share = shadow && (level != 4'd0);

//===== quad_texels (stations 1 - 4) =====
wire t_valid, t_wide;
wire [7:0] t_slot, t_bx0, t_bx1, t_by0, t_by1;
wire [3:0] t_level;
wire [39:0] t_x0, t_x1, t_y0, t_y1;
wire [19:0] t_wx, t_wy;
quad_texels texels_of_quad (
    .clk(clk), .valid(valid), .slot(slot), .level(level), .u(u), .v(v),
    .log2w(description[28:25]), .log2h(description[32:29]), .rule_u(description[37:36]), .rule_v(description[39:38]),
    .bilinear(description[35]), .shadow(shadow), .share(share),
    .out_valid(t_valid), .out_slot(t_slot), .out_level(t_level), .x0(t_x0), .x1(t_x1), .y0(t_y0), .y1(t_y1),
    .wx(t_wx), .wy(t_wy), .bx0(t_bx0), .bx1(t_bx1), .by0(t_by0), .by1(t_by1), .wide(t_wide)
);
//what the probe needs of the description, 4 clocks on; and "textured"
wire [33:0] at_probe;                    //{textured, start, log2h, log2w}
delay_lut #(.WIDTH(34), .DELAY(4), .START(8)) to_probe (
    .clk(clk), .advance(1'b1), .in({textured, description[24:0], description[32:29], description[28:25]}), .out(at_probe)
);
wire t_textured = t_valid && at_probe[33];

//===== The probe (its count comes 2 clocks after the quad goes in) =====
wire count_valid;
wire [15:0] count;
wire ans_valid, ans_miss;
wire [24:0] ans_burst;
wire [9:0] ans_place;
wire fill_room, probe_nearly_full, probe_idle;
probe the_probe (
    .clk(clk), .empty(empty), .valid(t_textured), .slot(t_slot), .level(t_level),
    .bx0(t_bx0), .bx1(t_bx1), .by0(t_by0), .by1(t_by1),
    .log2w(at_probe[3:0]), .log2h(at_probe[7:4]), .start(at_probe[32:8]), .room(fill_room),
    .count_valid(count_valid), .count(count),
    .ans_valid(ans_valid), .ans_miss(ans_miss), .ans_burst(ans_burst), .ans_place(ans_place),
    .nearly_full(probe_nearly_full), .idle(probe_idle)
);
//an untextured quad carries the count as it stands (it asks nothing)
reg [15:0] count_held = 16'd0;
always @(posedge clk) begin
    if (empty) count_held <= 16'd0;
    else if (count_valid) count_held <= count;
end
wire [15:0] count_now = count_valid ? count : count_held;

//===== Into the queue, 6 clocks after the quad came in =====
//(the texel numbers wait 2 clocks for the count; the rest of the quad waits 6)
reg p1_valid = 1'b0, p2_valid = 1'b0;
reg [211:0] p1, p2;                      //{wy, wx, y1, y0, x1, x0, level, slot}
always @(posedge clk) begin
    p1_valid <= t_valid;  p2_valid <= p1_valid;
    p1 <= {t_wy, t_wx, t_y1, t_y0, t_x1, t_x0, t_level, t_slot};
    p2 <= p1;
    wide <= t_textured && t_wide;
end
//(2026-11-18) a "texture only" slot: the texture x the fog's grey on red, green, blue (alpha x 255 = as it is); so
//the blend never needs "texture only" itself any more (its bit in the queue stays, always 0)
wire [31:0] colour_in = (textured && description[40]) ? {8'hFF, fog_grey, fog_grey, fog_grey} : colour;
//{rank 4, reflection 2, blend mode 2, fog term 24, colour 32, quad 10, mask 8, textured, cutout, texture only (0), format 2}
//(2026-12-11) rank = the slot number's low 4 bits (only shadow texels use it)
wire [86:0] at_queue;
delay_lut #(.WIDTH(87), .DELAY(6), .START(9)) to_queue (
    .clk(clk), .advance(1'b1),
    .in({slot[3:0], description[43:42] & {2{textured}}, blend, fog_term, colour_in, quad, mask, textured, description[41], 1'b0, description[34:33]}),
    .out(at_queue)
);

//===== The queue =====
//an entry: c 15-0, slot 23-16, level 27-24, x0 67-28, x1 107-68, y0 147-108, y1 187-148, wx 207-188, wy 227-208,
//          format 229-228, texture only 230, cutout 231, textured 232, mask 240-233, quad 250-241, colour 282-251,
//          the fog's part 306-283 (2026-11-18), the blend mode 308-307 (2026-11-19), the reflection 310-309 (2026-11-20),
//          the rank 314-311 (2026-12-11)
wire [314:0] entry = {at_queue, p2, count_now};
wire [314:0] front;
wire front_valid;
wire [9:0] waiting;
wire take;
line_ram #(.WIDTH(315), .ADDR_BITS(9)) queue (
    .clk(clk), .clear(1'b0), .push(p2_valid), .in(entry), .pop(take),
    .front(front), .front_valid(front_valid), .in_line(waiting)
);
always @(posedge clk) pause <= (waiting >= 10'd448) || probe_nearly_full;

//===== The fills =====
wire fill_valid, fill_done, fill_idle;
wire [9:0] fill_place;
wire [255:0] fill_data;
wire [15:0] done;
cache_fill fills (
    .clk(clk), .empty(empty),
    .ans_valid(ans_valid), .ans_miss(ans_miss), .ans_place(ans_place), .ans_burst(ans_burst), .room(fill_room),
    .req_valid(req_valid), .req_burst(req_burst), .req_grant(req_grant), .rd_valid(rd_valid), .rd_data(rd_data),
    .front_valid(front_valid), .front_count(front[15:0]),
    .fill_valid(fill_valid), .fill_place(fill_place), .fill_data(fill_data), .fill_done(fill_done),
    .done(done), .idle(fill_idle)
);

//===== The front quad is taken when done has reached its c and no fill is using the cache =====
wire read_ready;
wire [15:0] behind = done - front[15:0];                     //(16-bit counts that wrap: far less than 32,768 apart)
//THE GAP (2026-11-19, only with BLEND_GAP = 1): blend.v mixes a quad with what its slots hold; a quad one clock behind
//a quad with the same number needs that quad's colours before they are worked out (blend.v's "direct" loop does it
//inside one clock). Without that loop the later quad must come a clock later: it is simply not taken on that clock,
//as when the cache is busy; everything behind it waits in the queue as always. Only a MIXED quad waits (a solid one
//does not look at the old colours).
reg took_before = 1'b0;                  //a quad was taken on the clock before ...
reg [9:0] took_quad;                     //  ... this one
always @(posedge clk) begin
    took_before <= take;
    if (take) took_quad <= front[250:241];
end
wire gap_wait = (BLEND_GAP != 0) && took_before && (front[308:307] != 2'd0) && (front[250:241] == took_quad);
assign take = front_valid && read_ready && !behind[15] && !gap_wait;

//===== The 16 texels (3 stations) =====
wire texels_valid;
wire [255:0] texels;
cache_texels cache (
    .clk(clk),
    .read_valid(take), .read_ready(read_ready), .slot(front[23:16]), .level(front[27:24]),
    .x0(front[67:28]), .x1(front[107:68]), .y0(front[147:108]), .y1(front[187:148]),
    .out_valid(texels_valid), .out_texels(texels),
    .fill_valid(fill_valid), .fill_place(fill_place), .fill_data(fill_data), .fill_done(fill_done)
);
//what the blend needs beside the texels, 3 clocks on
//{rank 4, reflection 2, colour 32, cutout, texture only, format 2, wy 20, wx 20}
wire [81:0] at_blend;
delay_lut #(.WIDTH(82), .DELAY(3), .START(10)) to_blend (
    .clk(clk), .advance(1'b1), .in({front[314:311], front[310:309], front[282:251], front[231], front[230], front[229:228], front[227:188]}), .out(at_blend)
);

//===== The blend (4 stations), for each pixel =====
wire [3:0] keep;
wire [127:0] blended;
genvar i;
generate
    for (i = 0; i < 4; i = i + 1) begin : pixel
        texel_blend blend (
            .clk(clk),
            .t00(texels[64 * i +: 16]), .t10(texels[64 * i + 16 +: 16]), .t01(texels[64 * i + 32 +: 16]),
            .t11(texels[64 * i + 48 +: 16]),
            .wx(at_blend[5 * i +: 5]), .wy(at_blend[20 + 5 * i +: 5]), .format(at_blend[41:40]),
            .colour(at_blend[75:44]), .texture_only(at_blend[42]), .cutout(at_blend[43]), .reflect(at_blend[77:76]),
            .rank(at_blend[81:78]), .keep(keep[i]), .out(blended[32 * i +: 32])
        );
    end
endgenerate

//===== Out, 7 clocks after the quad was taken =====
wire [76:0] at_out;                      //{blend mode 2, fog term 24, colour 32, quad 10, mask 8, textured}
delay_lut #(.WIDTH(77), .DELAY(7), .START(11)) to_out (
    .clk(clk), .advance(1'b1), .in({front[308:307], front[306:283], front[282:251], front[250:241], front[240:233], front[232]}), .out(at_out)
);
//(2026-11-18) THE FOG'S PART, added to each pixel's red, green and blue after the blend, stopped at 255 (it can pass
//255 only by the two roundings); alpha as it is
wire [127:0] with_fog;
genvar fp, fc;
generate
    for (fp = 0; fp < 4; fp = fp + 1) begin : fog_pixel
        for (fc = 0; fc < 3; fc = fc + 1) begin : fog_channel
            wire [8:0] sum = {1'b0, blended[32 * fp + 8 * fc +: 8]} + {1'b0, at_out[51 + 8 * fc +: 8]};
            assign with_fog[32 * fp + 8 * fc +: 8] = sum[8] ? 8'hFF : sum[7:0];
        end
        assign with_fog[32 * fp + 24 +: 8] = blended[32 * fp + 24 +: 8];
    end
endgenerate
reg [6:0] on_the_way = 7'd0;             //a quad taken 1 .. 7 clocks ago
wire [SLOTS-1:0] kept;                   //slot t belongs to pixel t / (SLOTS / 4)
generate
    for (i = 0; i < SLOTS; i = i + 1) begin : slot_of
        assign kept[i] = keep[i / (SLOTS / 4)];
    end
endgenerate
//(the blend's answer and the delay line's are both ready 7 clocks after the quad was taken: registered here)
always @(posedge clk) begin
    on_the_way <= {on_the_way[5:0], take};
    out_valid <= on_the_way[6];
    out_quad <= at_out[18:9];
    out_mask <= at_out[0] ? (at_out[8:1] & kept) : at_out[8:1];
    out_colours <= at_out[0] ? with_fog : {4{at_out[50:19]}};  //(not textured: the one colour on all 4 pixels)
    out_blend <= at_out[76:75];
end

reg [3:0] in_texels = 4'd0;              //a quad that came in 1 .. 4 clocks ago (inside quad_texels)
reg pushed_before = 1'b0;                //(a quad shows in the queue's counts on the second clock after its push)
always @(posedge clk) begin
    in_texels <= {in_texels[2:0], valid};
    pushed_before <= p2_valid;
end
assign idle = probe_idle && fill_idle && !front_valid && (waiting == 10'd0) && !valid && (in_texels == 4'd0) && !t_valid
              && !p1_valid && !p2_valid && !pushed_before && (on_the_way == 7'd0) && !out_valid && !take;

endmodule
