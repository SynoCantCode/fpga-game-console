// blend.v (2026-11-19)
// TRANSPARENCY: the last step before a quad's colours go into tile memory. Every quad the texture path hands over
// goes through here. A see-through quad's colours are MIXED with the colours its samples already hold; a solid one
// (mode OFF) comes out as it went in. The same numbers as test/blend/blend_model.py, bit for bit.
//
// THE MODE (per triangle, it rides with the quad): 0 OFF, 1 NORMAL, 2 ADDITIVE, 3 DARKEN.
// THE AMOUNT is the new colour's own alpha byte a (0 .. 255), counted as A = a + (a >> 7) = 0 .. 256 (255 = all of it).
// For each of the quad's 8 sample slots that is written, for red, green and blue (old = what the slot holds now):
//   NORMAL    new x A + old x (256 - A)          glass, smoke: the new colour over the old one
//   ADDITIVE  new x A + old x 256, at most 255   fire, glows: the new colour's light added
//   DARKEN              old x (256 - A)          shadows: the old colour made darker, the new colour not used
//   OFF       new                                the new colour replaces the old one, as before this part existed
// all + 128, then divided by 256. The stored alpha byte: OFF writes the new one; a mixed write keeps the old one.
//
// ONE CIRCUIT FOR ALL FOUR. Every line above is     new_part + old x keep    with
//   new_part = (new, or 0 for DARKEN) x amount      amount = A, or 256 for OFF
//   keep     = 256 - amount, or 256 for ADDITIVE    (so OFF keeps 0 of the old colour: it comes out as new exactly)
// The model writes it as old + ((d x A + 128) >> 8) with d = new - old, new or - old: the same number for every old,
// new and a (old x 256 has nothing below the point): test/blend/blend_form_check.py tries every case.
// new_part does not need the old colour, so it is multiplied a clock earlier (one multiplier per pixel and channel:
// 12); old x keep is one multiplier per sample slot and channel: 24.
//
// CLOCK BY CLOCK (a quad may come on every clock; every quad, mixed or not, takes the same 4 clocks: nothing waits)
//   clock  station  what happens to the quad
//   0      ASK      it is on the texture path's output registers. Its number goes to tile memory's colour banks
//                   (read_quad): "what do these 8 slots hold?"
//   1      OLD      memory's answer is here. For each slot the old colour is picked: memory's, or a NEWER one from a
//                   quad ahead of this one (FORWARDING, below). new x amount is multiplied. Into registers.
//   2      TIMES    old x keep is multiplied (and new_part gets its + 128). Into registers.
//   3      ADD      the two parts are added, / 256, stopped at 255: the colour to write. Into the output registers.
//   4      WRITE    the output registers hold it: tile memory writes the enabled slots at the end of this clock.
//
// FORWARDING: THE NEWEST WRITER WINS. Memory's answer (clock 1) is what the banks held at the end of clock 0. A quad
// that came in 1, 2, 3 or 4 clocks before this one, with THE SAME QUAD NUMBER, has not been written by then (4 clocks
// before: it is written on that very clock, and a block RAM read and written at one address on one clock gives junk on
// the chip: tile_bank.v). So for each slot such a quad writes, ITS colour is the old colour, not memory's:
//   the quad ahead by   is, on this quad's clock 1, at   its colour is taken
//   4 clocks            (written the clock before)       at OLD, from "last": a copy of what was written
//   3 clocks            WRITE                            at OLD, from the output registers
//   2 clocks            ADD                              at OLD, from ADD's sum (before its register)
//   1 clock             TIMES (not worked out yet)       ONE CLOCK LATER, at TIMES, from ADD's sum: "direct"
// The nearest one wins (1 before 2 before 3 before 4 before memory). Only slots that quad writes; per slot.
// A quad 5 or more clocks ahead is in memory's answer.
// THE LONG PATH: "direct" is a loop inside one clock: ADD's registers -> add -> stop at 255 -> pick -> multiply ->
// TIMES' registers. It is why the mix is split so that only ONE multiply and one add depend on the old colour.
// It cannot be cut into two clocks: the quad one clock behind needs the whole answer by then.
// THE OTHER WAY, KEPT READY (DIRECT = 0, with texture_path.v's BLEND_GAP = 1; gpu_back_half.v's BLEND_DIRECT = 0 sets
// both): the pick is left out, and the texture path does not hand over a MIXED quad on the clock right after a quad
// with the same number: that quad waits one clock at its queue's front (its THE GAP). Then no path here is longer
// than one multiply or one add. Both ways give the same pictures (test/blend/blend_frame_check.py BLEND_HOLD).
//
// THE END OF A TILE: "busy" = 1 while a quad is at OLD, TIMES, ADD or WRITE. The back half adds it to the raster's
// busy, so the tile controller swaps the tile memory's sides only after the last quad's WRITE clock.

module blend #(
    parameter SLOTS = 8,                    //sample slots per quad: 4 pixels x 2 samples
    parameter DIRECT = 1                    //1 = a quad right behind one with the same number is mixed correctly
) (
    input wire clk,
    input wire reset,

    //===== A quad from the texture path (clock 0) =====
    input wire [SLOTS-1:0] in_enable,       //the slots to write (all 0: no quad on this clock)
    input wire [9:0] in_quad,               //which quad of the tile
    input wire [127:0] in_colours,          //pixel p's new colour 0xAARRGGBB at p x 32 (slots p x 2 and p x 2 + 1)
    input wire [1:0] in_mode,               //0 OFF, 1 NORMAL, 2 ADDITIVE, 3 DARKEN

    //===== The old colours: tile memory's drawing side, colour banks =====
    output wire [9:0] read_quad,
    input wire [SLOTS*32-1:0] read_colour,  //slot t's colour at t x 32, one clock after read_quad

    //===== The colour write into tile memory (clock 4) =====
    output reg [9:0] write_quad,
    output reg [SLOTS-1:0] write_enable,
    output reg [SLOTS*32-1:0] write_colour,

    output wire busy                        //1 = a quad is still on its way through here
);

localparam OFF = 2'd0, ADDITIVE = 2'd2, DARKEN = 2'd3;      //(1 = NORMAL)
localparam SPP = SLOTS / 4;                 //samples per pixel: slot t belongs to pixel t / SPP

//==================================================================================================================
//  Clock 0: ASK
//==================================================================================================================
assign read_quad = in_quad;

//the quad at OLD (clock 1)
reg o_valid;
reg [SLOTS-1:0] o_enable;
reg [9:0] o_quad;
reg [127:0] o_colours;
reg [1:0] o_mode;
always @(posedge clk) begin
    o_valid <= reset ? 1'b0 : (in_enable != 0);
    o_enable <= reset ? {SLOTS{1'b0}} : in_enable;
    o_quad <= in_quad;
    o_colours <= in_colours;
    o_mode <= in_mode;
end

//==================================================================================================================
//  The registers of the later stations (declared here: OLD's forwarding reads them)
//==================================================================================================================
//the quad at TIMES (clock 2)
reg t_valid;
reg [SLOTS-1:0] t_enable;
reg [9:0] t_quad;
reg t_off;                                  //its mode is OFF
reg [SLOTS*32-1:0] t_old;                   //each slot's old colour, as picked at OLD
reg [SLOTS-1:0] t_direct;                   //this slot's old colour is the one the quad ahead works out on this clock
reg [4*9-1:0] t_keep;                       //each pixel's keep (0 .. 256)
reg [4*8-1:0] t_new_alpha;                  //each pixel's new alpha byte (what OFF writes)
wire [4*3*16-1:0] t_new_part;               //pixel p, channel c at (p x 3 + c) x 16: new x amount (registers, below)

//the quad at ADD (clock 3)
reg a_valid;
reg [SLOTS-1:0] a_enable;
reg [9:0] a_quad;
reg [SLOTS*8-1:0] a_alpha;                  //each slot's alpha byte to write
reg [4*3*17-1:0] a_new_part;                //new x amount + 128
wire [SLOTS*3*16-1:0] a_old_part;           //slot t, channel c at (t x 3 + c) x 16: old x keep (registers, below)

//the quad written on the clock before (FORWARDING's "last")
reg [SLOTS-1:0] l_enable;
reg [9:0] l_quad;
reg [SLOTS*32-1:0] l_colour;

//==================================================================================================================
//  Clock 3: ADD (written out before OLD and TIMES: both take its sum for forwarding)
//==================================================================================================================
//each slot's colour to write: each channel = (old x keep + new x amount + 128) / 256, stopped at 255
wire [SLOTS*32-1:0] mixed;
genvar s, c;
generate
    for (s = 0; s < SLOTS; s = s + 1) begin : add_slot
        for (c = 0; c < 3; c = c + 1) begin : add_channel
            wire [16:0] sum = {1'b0, a_old_part[(s * 3 + c) * 16 +: 16]} + a_new_part[((s / SPP) * 3 + c) * 17 +: 17];
            assign mixed[s * 32 + c * 8 +: 8] = sum[16] ? 8'hFF : sum[15:8];
        end
        assign mixed[s * 32 + 24 +: 8] = a_alpha[s * 8 +: 8];
    end
endgenerate

//==================================================================================================================
//  Clock 1: OLD
//==================================================================================================================
//----- each slot's old colour: the nearest quad ahead with the same number that writes this slot, else memory's -----
wire same_as_times = (t_quad == o_quad);         //the quad 1 clock ahead
wire same_as_add   = (a_quad == o_quad);         //2 clocks ahead
wire same_as_write = (write_quad == o_quad);     //3 clocks ahead
wire same_as_last  = (l_quad == o_quad);         //4 clocks ahead
wire [SLOTS*32-1:0] old_picked;
generate
    for (s = 0; s < SLOTS; s = s + 1) begin : old_slot
        assign old_picked[s * 32 +: 32] = (same_as_add && a_enable[s])       ? mixed[s * 32 +: 32]
                                        : (same_as_write && write_enable[s]) ? write_colour[s * 32 +: 32]
                                        : (same_as_last && l_enable[s])      ? l_colour[s * 32 +: 32]
                                        :                                      read_colour[s * 32 +: 32];
    end
endgenerate

//----- each pixel's amount (0 .. 256) and how much of the old colour is kept -----
function [8:0] amount_of(input [7:0] alpha, input [1:0] mode);
    amount_of = (mode == OFF) ? 9'd256 : ({1'b0, alpha} + {8'd0, alpha[7]});
endfunction
function [8:0] keep_of(input [8:0] amount, input [1:0] mode);
    keep_of = (mode == ADDITIVE) ? 9'd256 : (9'd256 - amount);
endfunction

//----- new x amount: one multiplier per pixel and channel (the product straight into a register) -----
generate
    for (s = 0; s < 4; s = s + 1) begin : new_pixel
        wire [8:0] amount = amount_of(o_colours[s * 32 + 24 +: 8], o_mode);
        for (c = 0; c < 3; c = c + 1) begin : new_channel
            wire [7:0] new_in = (o_mode == DARKEN) ? 8'd0 : o_colours[s * 32 + c * 8 +: 8];
            reg [15:0] product;                  //at the most 255 x 256
            always @(posedge clk) product <= new_in * amount;
            assign t_new_part[(s * 3 + c) * 16 +: 16] = product;
        end
    end
endgenerate

integer p;
always @(posedge clk) begin
    t_valid <= reset ? 1'b0 : o_valid;
    t_enable <= reset ? {SLOTS{1'b0}} : o_enable;
    t_quad <= o_quad;
    t_off <= (o_mode == OFF);
    //(OFF does not look at the old colour: 0, so that whatever memory answered cannot matter)
    t_old <= (o_mode == OFF) ? {SLOTS*32{1'b0}} : old_picked;
    t_direct <= (DIRECT != 0 && o_mode != OFF && same_as_times) ? t_enable : {SLOTS{1'b0}};
    for (p = 0; p < 4; p = p + 1) begin
        t_keep[p * 9 +: 9] <= keep_of(amount_of(o_colours[p * 32 + 24 +: 8], o_mode), o_mode);
        t_new_alpha[p * 8 +: 8] <= o_colours[p * 32 + 24 +: 8];
    end
end

//==================================================================================================================
//  Clock 2: TIMES
//==================================================================================================================
//----- old x keep: one multiplier per slot and channel (the product straight into a register) -----
//(the old colour: what OLD picked, or "direct": the quad one clock ahead is at ADD now, its sum is the old colour)
wire [SLOTS*32-1:0] old_now;
generate
    for (s = 0; s < SLOTS; s = s + 1) begin : times_slot
        assign old_now[s * 32 +: 32] = t_direct[s] ? mixed[s * 32 +: 32] : t_old[s * 32 +: 32];
        for (c = 0; c < 3; c = c + 1) begin : times_channel
            wire [7:0] old_in = old_now[s * 32 + c * 8 +: 8];
            wire [8:0] keep = t_keep[(s / SPP) * 9 +: 9];
            reg [15:0] product;                  //at the most 255 x 256
            always @(posedge clk) product <= old_in * keep;
            assign a_old_part[(s * 3 + c) * 16 +: 16] = product;
        end
    end
endgenerate

integer t;
always @(posedge clk) begin
    a_valid <= reset ? 1'b0 : t_valid;
    a_enable <= reset ? {SLOTS{1'b0}} : t_enable;
    a_quad <= t_quad;
    for (t = 0; t < 4 * 3; t = t + 1)
        a_new_part[t * 17 +: 17] <= {1'b0, t_new_part[t * 16 +: 16]} + 17'd128;
    for (t = 0; t < SLOTS; t = t + 1)
        a_alpha[t * 8 +: 8] <= t_off ? t_new_alpha[(t / SPP) * 8 +: 8] : old_now[t * 32 + 24 +: 8];
end

//==================================================================================================================
//  Clock 3 -> 4: the sum into the output registers; clock 4: WRITE; and the copy of what was written ("last")
//==================================================================================================================
reg w_valid;
always @(posedge clk) begin
    w_valid <= reset ? 1'b0 : a_valid;
    write_enable <= reset ? {SLOTS{1'b0}} : a_enable;
    write_quad <= a_quad;
    write_colour <= mixed;
    l_enable <= reset ? {SLOTS{1'b0}} : write_enable;
    l_quad <= write_quad;
    l_colour <= write_colour;
end

assign busy = o_valid || t_valid || a_valid || w_valid;

endmodule
