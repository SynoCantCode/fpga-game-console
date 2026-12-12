// texture_slots.v (2026-11-15)
// THE TEXTURE SLOTS: 256 descriptions of textures. The CPU writes a slot through the GPU's registers (TEXTURE_BASE,
// then TEXTURE_SLOT: gpu_registers.v); a TEXTURE k command in the list says "the triangles from here use slot k"; the
// slot's number travels with each triangle in its card; the back half reads the description when it starts drawing
// that triangle in a tile.
//
// A DESCRIPTION (44 bits; 42 before 2026-11-20):
//   bits  0 - 24   where the texture starts in DDR3, in bursts (32 bytes); level L of its mipmaps starts at
//                  start + 2 S - (2 S >> L), S = the bursts of the full-size level (docs/GPU_textures_plan.md)
//   bits 25 - 28   log2 of the width in texels (3 .. 10: 8 .. 1,024)
//   bits 29 - 32   log2 of the height
//   bits 33 - 34   the format: 0 = RGB 565, 1 = ARGB 1555 (1 cutout bit), 2 = ARGB 4444 (16 see-through levels)
//   bit  35        1 = bilinear (the 4 nearest texels blended), 0 = nearest (sharp)
//   bits 36 - 37   the edge rule for u: 0 = repeat, 1 = clamp, 2 = mirror
//   bits 38 - 39   the edge rule for v
//   bit  40        1 = texture only (not multiplied by the pixel's colour)
//   bit  41        1 = cutout (a texel whose alpha is under half leaves the pixel untouched)
//   bits 42 - 43   (2026-11-20) REFLECTION: 0 = an ordinary texture; 1 / 2 / 3 = a SURROUNDINGS PICTURE (a reflective
//                  triangle's: projection.v, REFLECTIONS), ADDED to the lit colour at 32 / 64 / 128 of 255
//                  (texel_blend.v)
//
// One write place and one read place (a plain block RAM, like tile_bank.v). A read takes one clock.
// THE RULE: a slot is not rewritten while frames that use it are still being drawn (the back half draws a frame one
// frame after its list was read). A read of the slot being written in the same tick gets nothing reliable from the
// chip; with COLLISION_JUNK defined (tests only) it gets random junk, so a test that leans on it fails.

module texture_slots (
    input wire clk,

    //===== Writing (from the registers) =====
    input wire write,                       //1 for one clock: slot write_slot = write_description
    input wire [7:0] write_slot,
    input wire [43:0] write_description,

    //===== Reading (the back half) =====
    input wire [7:0] read_slot,
    output reg [43:0] description           //read_slot's description, one tick later
);

reg [43:0] slots [0:255];

always @(posedge clk) begin
    if (write)
        slots[write_slot] <= write_description;
end

`ifdef COLLISION_JUNK
always @(posedge clk) begin
    if (write && read_slot == write_slot) description <= {$random, $random};
    else description <= slots[read_slot];
end
`else
always @(posedge clk) begin
    description <= slots[read_slot];
end
`endif

endmodule
