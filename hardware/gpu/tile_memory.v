// tile_memory.v
// The GPU's tile memory: everything about one 64 x 32 tile while it is drawn, inside the chip (block RAM).
//
// 2x ANTI-ALIASING (2026-11-12; was 4x): every pixel keeps 2 SAMPLES (colour + depth each). A quad's 4 pixels x
// 2 samples = SLOTS = 8 slots (slot = pixel x 2 + sample), each in its own bank, so all can be read and written in
// the same clock.
// Two identical SIDES, each with a colour buffer and a depth buffer (SLOTS banks each, one per slot):
//   - one side is DRAWING: the raster reads and writes it, a quad (2 x 2 pixels, 8 samples) every clock
//   - the other side is WRITING OUT: the finished tile before it is read out (for DDR3), and wiped clean as it goes
//   - "swap" makes them trade jobs when a tile is finished
// So drawing never waits for the write-out, and every tile starts on a clean side.
//
// Where a pixel lives (inside the tile, x is 0 .. 63 and y is 0 .. 31):
//   lane / bank = {y[0], x[0]}:   0 = top-left of its quad, 1 = top-right, 2 = bottom-left, 3 = bottom-right
//   quad        = {y[4:1], x[5:1]}: which of the 512 quads (32 across x 16 down), the address inside each bank
//   (the quad numbers coming in are 10 bits, {quad row, quad column}; the quad row is never above 15, so its top
//   bit is always 0 and the banks use the bottom 9 bits)
// A quad's slots travel together, 32 bits each: slot t in bits t x 32 + 31 : t x 32 (pixel p's samples are
// slots p x 2 and p x 2 + 1).
//
// Depth: bigger = closer (1 / distance); 0 = nothing drawn yet (infinitely far).
// Reads take one clock (block RAM): the quad number goes in, its 4 pixels come out on the next tick.
// Size: 2 sides x (8 colour + 8 depth) banks = 32 tile_banks = 32 block RAMs (each exactly full: 512 x 32 bits).
// At start-up the memory holds leftovers: the GPU's controller wipes both sides once (a write-out pass on each).

module tile_memory #(
    parameter SLOTS = 8                     //sample slots per quad: 4 pixels x 2 samples (2x anti-aliasing)
) (
    input wire clk,
    input wire reset,

    input wire swap,                        //1 for one clock: the sides trade jobs (drawing <-> writing out)
    input wire [31:0] clear_colour,         //what a wiped pixel becomes (the background, e.g. the sky)

    //===== The drawing side: the 4 lanes =====
    input wire [9:0] draw_read_quad,        //read: which quad's depths (the raster's depth test)
    output wire [SLOTS*32-1:0] draw_read_depth,    //  its depths, one clock later
    input wire [9:0] colour_read_quad,      //read: which quad's colours (2026-11-19, transparency: blend.v asks for
                                            //  the colours a quad is mixed with, many clocks after its depth test:
                                            //  the colour banks' read port has its own quad number, as their write
                                            //  port has. Before, both reads used draw_read_quad and nothing in the
                                            //  GPU looked at the colours.)
    output wire [SLOTS*32-1:0] draw_read_colour,   //  its colours, one clock later

    input wire [9:0] draw_write_quad,       //write: which quad (the depth writes)
    input wire [9:0] colour_write_quad,     //  the colour writes' own quad (smooth shading: the raster's colour lane
                                            //  writes a quad's colours later than its depths)
    input wire [SLOTS-1:0] colour_write_enable,  //  one bit per slot: write this slot's colour
    input wire [SLOTS-1:0] depth_write_enable,   //  one bit per slot: write this slot's depth
    input wire [SLOTS*32-1:0] draw_write_colour,
    input wire [SLOTS*32-1:0] draw_write_depth,

    //===== The writing-out side =====
    input wire [9:0] out_quad,              //which quad to take
    input wire out_take,                    //1 = read this quad's 4 colours AND wipe it (colour + depth) for its next tile
    output wire [SLOTS*32-1:0] out_colour          //  its colours, one clock later (from before the wipe)
);

//===== Which side does what =====
//drawing_side = 0: side 0 draws, side 1 writes out.  drawing_side = 1: the other way round.
reg drawing_side;
always @(posedge clk) begin
    if (reset)
        drawing_side <= 1'b0;
    else if (swap)
        drawing_side <= !drawing_side;
end

//The banks answer one clock after they're asked, so remember which side was drawing WHEN they were asked
//(a swap in between must not mix up whose answer is whose)
reg answer_side;
always @(posedge clk) answer_side <= drawing_side;

//===== The wipe lands ONE TICK AFTER its read (2026-11-12) =====
//The write-out reads a quad and wipes it. Done on the same tick (read and write of one address at once), the block
//RAM promises nothing about the read: GW5A block RAMs have no read-before-write mode, and on the board a bit of a
//sample now and then came back already wiped (one pixel 2 too dark at a tile's top, ~1 frame in 12). So the read
//goes first, and the wipe of that quad lands on the next tick, while the next quad is read: never the same address
//on the same tick. (The reader never asks for one quad twice in a row, and the sides swap only after the write-out
//has finished, several ticks after its last wipe.)
reg wipe_now;                    //1 = wipe wipe_quad on this tick (it was read on the tick before)
reg [8:0] wipe_quad;
always @(posedge clk) begin
    wipe_now <= reset ? 1'b0 : out_take;
    wipe_quad <= out_quad[8:0];
end
`ifdef __ICARUS__
`define TILE_MEMORY_CHECKS
`endif
`ifdef VERILATOR
`define TILE_MEMORY_CHECKS
`endif
`ifdef TILE_MEMORY_CHECKS
//(tests only) a quad taken on a swap's tick would have its wipe land after the swap, on the wrong side. (A wipe
//landing ON the swap's tick is fine: the side changes at the end of that tick.)
always @(posedge clk) if (!reset && swap && out_take) $display("TILE MEMORY ERROR: a quad taken on a swap's tick");
`endif

//===== The banks (2 sides x SLOTS x colour + depth) =====
//Each bank's answer, side s and slot l at bits [(s * SLOTS + l) * 32 +: 32]
wire [2*SLOTS*32-1:0] colour_answer, depth_answer;

genvar s, l;
generate
    for (s = 0; s < 2; s = s + 1) begin : side
        //is this side the drawing one right now?
        wire drawing = (drawing_side == s);

        for (l = 0; l < SLOTS; l = l + 1) begin : lane
            //Colour bank: the lane draws into it, or the write-out reads it and (a tick later) wipes it to the background
            tile_bank colour (
                .clk(clk),
                .write_enable (drawing ? colour_write_enable[l]           : wipe_now),
                .write_address(drawing ? colour_write_quad[8:0]           : wipe_quad),
                .write_data   (drawing ? draw_write_colour[l * 32 +: 32]  : clear_colour),
                .read_address (drawing ? colour_read_quad[8:0]            : out_quad[8:0]),
                .read_data(colour_answer[(s * SLOTS + l) * 32 +: 32])
            );

            //Depth bank: the lane tests and writes it, or the write-out wipes it to 0 (nothing drawn yet)
            tile_bank depth (
                .clk(clk),
                .write_enable (drawing ? depth_write_enable[l]            : wipe_now),
                .write_address(drawing ? draw_write_quad[8:0]             : wipe_quad),
                .write_data   (drawing ? draw_write_depth[l * 32 +: 32]   : 32'd0),
                .read_address (draw_read_quad[8:0]),
                .read_data(depth_answer[(s * SLOTS + l) * 32 +: 32])
            );
        end
    end
endgenerate

//===== The answers: the drawing side's to the lanes, the other side's to the write-out =====
assign draw_read_colour = (answer_side == 1'b0) ? colour_answer[SLOTS*32-1:0] : colour_answer[2*SLOTS*32-1:SLOTS*32];
assign draw_read_depth  = (answer_side == 1'b0) ? depth_answer[SLOTS*32-1:0]     : depth_answer[2*SLOTS*32-1:SLOTS*32];
assign out_colour       = (answer_side == 1'b0) ? colour_answer[2*SLOTS*32-1:SLOTS*32] : colour_answer[SLOTS*32-1:0];

endmodule
