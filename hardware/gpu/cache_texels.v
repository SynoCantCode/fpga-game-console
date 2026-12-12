// cache_texels.v (textures step 6, 2026-11-17)
// THE TEXTURE CACHE'S TEXELS: 16,384 texels of 16 bits (32 KB = 32 block RAMs), read 16 AT A TIME: the 4 texels each
// of a quad's 4 pixels blends, in one clock. The same numbers as test/texture/tex_cache.py (place_of, texel_address,
// fill, read), which the test compares with.
//
// WHERE A TEXEL SITS: its block (x >> 2, y >> 2) has one place of the cache's 32 x 32 (cache_address.v):
//     across = (block x + 5 x mix) mod 32,  down = (block y + 11 x mix) mod 32,  mix = 7 x slot + 3 x level
// and inside the place the texel is in GROUP (x even / odd, y even / odd) at
//     address = {down 5, across 5, bit 1 of y, bit 1 of x}                      (4,096 texels a group)
// WHY 4 GROUPS: the 4 texels a pixel blends are (x0, y0), (x1, y0), (x0, y1), (x1, y1) with x1 next to x0 and y1 next
// to y0 (or the same, at a clamped edge or with bilinear off): one from each group, never two from the same group
// unless they are the same texel. So a pixel needs ONE read from each group.
// 4 PIXELS: each group is kept TWICE (2 copies), each copy a memory with two places that read at once (texel_ram.v):
// 2 x 2 = 4 reads a clock from each group = the quad's 4 pixels.  4 groups x 2 copies x 4 block RAMs = 32.
//
// A READ (3 stations; one may come every clock):
//     1  ADDRESS  for each group and pixel: the one of the pixel's x (x0 or x1) and y (y0 or y1) that is in this
//                 group, and its address
//     2  READ     the 16 memory places
//     3  SORT     each pixel's 4 texels put back in the order (x0, y0), (x1, y0), (x0, y1), (x1, y1)
// A FILL (a burst = a 4 x 4 block = 4 texels for each group; texel (x, y) of the block at bits 16 x (4 y + x)):
// 2 clocks: each copy writes 2 texels through its two places on each. fill_valid is held until fill_done = 1 (on
// the second clock).
// READS AND FILLS NEVER SHARE A CLOCK (so the block RAM rule "never read a place being written" can't be broken):
// a read is only taken while fill_valid = 0 (read_ready = 1), and a fill waits for a read that is in station 1.

module cache_texels (
    input wire clk,

    //===== A read: a quad's 4 pixels =====
    input wire read_valid,                  //(only with read_ready = 1)
    output wire read_ready,
    input wire [7:0] slot,
    input wire [3:0] level,
    input wire [39:0] x0, x1, y0, y1,       //pixel p's texel columns and rows at bits 10 x p (at this level)
    output reg out_valid = 1'b0,
    output reg [255:0] out_texels,          //pixel p's texel k at bits 64 x p + 16 x k; k: (x0,y0) (x1,y0) (x0,y1) (x1,y1)

    //===== A fill: a burst into a place =====
    input wire fill_valid,
    input wire [9:0] fill_place,            //{down, across}
    input wire [255:0] fill_data,
    output wire fill_done
);

assign read_ready = !fill_valid;

//===== The place's shift for this slot and level (as cache_address.v) =====
wire [4:0] seven_slots = {slot[1:0], 3'b000} - slot[4:0];
wire [4:0] three_levels = {level[3:0], 1'b0} + {1'b0, level};
wire [4:0] mix = seven_slots + three_levels;
wire [4:0] five_mix = {mix[2:0], 2'b00} + mix;
wire [4:0] eleven_mix = {mix[1:0], 3'b000} + {mix[3:0], 1'b0} + mix;

//===== The fill's two clocks =====
reg s1_valid = 1'b0;                     //a read is in station 1 (its memory read is on this clock)
reg second = 1'b0;                       //the fill's second clock
wire filling = fill_valid && !s1_valid;  //the memories write on this clock
assign fill_done = filling && second;
always @(posedge clk) begin
    s1_valid <= read_valid && read_ready;
    if (filling) second <= !second;
end

//===== Station 1 (ADDRESS) and 2 (READ), for each group and pixel =====
wire [15:0] read [0:15];                 //group g, pixel p at g x 4 + p
reg [15:0] s1_parity;                    //pixel p: {y1[0], y0[0], x1[0], x0[0]} at bits 4 x p
reg [15:0] s2_parity;
reg s2_valid = 1'b0;
integer q;
always @(posedge clk) begin
    for (q = 0; q < 4; q = q + 1)
        s1_parity[q * 4 +: 4] <= {y1[q * 10], y0[q * 10], x1[q * 10], x0[q * 10]};
    s2_parity <= s1_parity;
    s2_valid <= s1_valid;
end

genvar g, c, p;
generate
    for (g = 0; g < 4; g = g + 1) begin : group
        //the group's 4 texels of the burst being filled: x = (g's x bit) + 2 t[0], y = (g's y bit) + 2 t[1]
        wire [15:0] fill_texel [0:3];
        for (p = 0; p < 4; p = p + 1) begin : burst_texel
            assign fill_texel[p] = fill_data[16 * (4 * ((g >> 1) + 2 * (p >> 1)) + ((g & 1) + 2 * (p & 1))) +: 16];
        end
        //each pixel's read address in this group
        reg [11:0] address [0:3];
        for (p = 0; p < 4; p = p + 1) begin : pixel
            wire [9:0] x = (x0[p * 10] == (g & 1)) ? x0[p * 10 +: 10] : x1[p * 10 +: 10];
            wire [9:0] y = (y0[p * 10] == ((g >> 1) & 1)) ? y0[p * 10 +: 10] : y1[p * 10 +: 10];
            wire [4:0] across = x[6:2] + five_mix;
            wire [4:0] down = y[6:2] + eleven_mix;
            always @(posedge clk) address[p] <= {down, across, y[1], x[1]};
        end
        for (c = 0; c < 2; c = c + 1) begin : copy
            //place A: pixel 2 c (reads), fill texels 0 then 2;  place B: pixel 2 c + 1, fill texels 1 then 3
            texel_ram #(.ADDRESS_BITS(12)) memory (
                .clk(clk),
                .a_use(filling || s1_valid), .a_write(filling),
                .a_address(filling ? {fill_place, second, 1'b0} : address[2 * c]),
                .a_texel_in(second ? fill_texel[2] : fill_texel[0]),
                .a_texel(read[g * 4 + 2 * c]),
                .b_use(filling || s1_valid), .b_write(filling),
                .b_address(filling ? {fill_place, second, 1'b1} : address[2 * c + 1]),
                .b_texel_in(second ? fill_texel[3] : fill_texel[1]),
                .b_texel(read[g * 4 + 2 * c + 1])
            );
        end
    end
endgenerate

//===== Station 3: SORT: pixel p's texel (xi, yj) is the one read from group {yj's low bit, xi's low bit} =====
integer pp;
always @(posedge clk) begin
    out_valid <= s2_valid;
    for (pp = 0; pp < 4; pp = pp + 1) begin
        out_texels[64 * pp +  0 +: 16] <= read[{s2_parity[pp * 4 + 2], s2_parity[pp * 4 + 0]} * 4 + pp];     //(x0, y0)
        out_texels[64 * pp + 16 +: 16] <= read[{s2_parity[pp * 4 + 2], s2_parity[pp * 4 + 1]} * 4 + pp];     //(x1, y0)
        out_texels[64 * pp + 32 +: 16] <= read[{s2_parity[pp * 4 + 3], s2_parity[pp * 4 + 0]} * 4 + pp];     //(x0, y1)
        out_texels[64 * pp + 48 +: 16] <= read[{s2_parity[pp * 4 + 3], s2_parity[pp * 4 + 1]} * 4 + pp];     //(x1, y1)
    end
end

endmodule
