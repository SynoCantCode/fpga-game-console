// fog.v
// THE FOG UNIT (2026-11-13): blends each quad's 4 pixel colours toward the FOG COLOUR, more the further away the quad
// is. It sits in the raster's colour lane. The math is test/fog/fog_model.py, number for number; the plan is
// docs/GPU_lighting_fog_plan.md.
//
//       pixel = colour + (fog colour - colour) x f           f = 0 (clear) ... 1 (all fog), from a TABLE
//
// HOW FAR: q at the quad's centre (q = near / distance, the near limit = 2^32: bigger = closer). The table's 256 rows
// are spaced by DOUBLINGS of the distance (16 rows a doubling, 16 doublings): q's top 1 bit says which doubling, the
// 4 bits under it (turned over) which row in it, the next 8 bits (turned over) the FRACTION of the way to the next
// row. A row holds this row's f (bits 0 - 7) and the next row's (bits 8 - 15); the two are blended by the fraction.
//
// THE STATIONS (q goes in at the lane's start; the 4 pixels' colours arrive WAIT + 4 clocks later, at its end):
//   A1 FIND      where q's top 1 bit is
//   A2 ROW       q shifted so that bit is on top: the row and the fraction
//   A3 TABLE     the row's two values (the table: 256 x 16 bits, written through the write port)
//   A3B HOLD     the two values caught in plain registers (2026-11-15: a block RAM's read output is slow; straight
//                into A4's logic multiply it missed by 0.12 ns in a lamps build); the amount's wait is one shorter
//   A4 PARTS     this x (256 - fraction), next x fraction (two small multiplies)
//   A5 AMOUNT    their sum / 256; 255 counts as 1.0 (0 .. 256); 0 if not fogged
//   (WAIT - 1 clocks: the amount waits for the lane to finish the pixels' colours)
// (A4 and A5 were one station: two logic multiplies, the adds and the switch in one clock missed by 0.94 ns in the
// fog build's layout 2, 2026-11-13. Split; the pixels still come WAIT + 4 clocks after their q.)
//   B0 DIFF      for each pixel's red, green, blue: fog - colour (2026-11-15: its own station; the subtract and the
//                logic multiply in one clock had 0.03 ns to spare in a lamps build)
//   B1 TIMES     that x amount
//   B2 ADD       colour + (that + 128) / 256; alpha kept
// The multiplies are small (8 x 9 and 9 x 9 bits): built from logic, not DSP blocks (as lighting.v's small ones).
//
// THE SPLIT, for a TEXTURED quad (2026-11-18). WHAT WAS WRONG: the texture path multiplied the texture by the colour
// this unit had already fogged: a far textured floor came out as texture x fog colour (dark) instead of the fog
// colour, and a "texture only" slot was never fogged (test/texture/tex_audit.py). The fog must come AFTER the
// texture: texel x c x (1 - f) + F x f = texel x [c x (1 - f)] + [F x f]. So with split_in = 1 (the quad's triangle
// has a texture) pixels_out is the colour only MADE DIMMER: (c x (64 - a) + 32) / 64, no fog colour added (the same
// adders, the fog colour's bits turned off), and beside it come, for every quad:
//   term_out   the fog's own part (F x a + 32) / 64, red, green, blue: the texture path adds it after the blend
//   grey_out   255 made dimmer the same way: what a "texture only" slot's texture is multiplied by
// With split_in = 0 pixels_out is the fogged colour exactly as before.
// Every number has its own named register or a plain vector (no register lists: Gowin merges those into RAM); the
// table is the one real memory.
module fog #(
    parameter PIXELS = 4,                    //how many colours are blended (the raster: 1 per quad, 2026-11-17)
    parameter WAIT = 12                      //clocks between AMOUNT and the pixels' colours arriving
) (
    input wire clk,

    //===== The quad entering the lane =====
    input wire [31:0] q_in,                  //q at the quad's centre (0 counts as 1: as far as can be)
    input wire fogged_in,                    //1 = fog this quad's pixels

    //===== The quad's 4 pixel colours, WAIT + 4 clocks after its q =====
    input wire [PIXELS*32-1:0] pixels_in,            //pixel i's 0xAARRGGBB at [i x 32]
    input wire split_in,                             //(with the colours, 2026-11-18) 1 = a textured quad: THE SPLIT
    output wire [PIXELS*32-1:0] pixels_out,          //3 clocks later (B0, B1, B2; 2 before 2026-11-15)
    output wire [23:0] term_out,                     //(with pixels_out) the fog's own part 0xRRGGBB (0 if not fogged)
    output wire [7:0] grey_out,                      //(with pixels_out) 255 made dimmer by the fog (255 if not fogged)

    //===== Settings =====
    input wire [23:0] fog_colour,            //0xRRGGBB
    input wire table_write,                  //1 for one clock: row table_row = table_word
    input wire [7:0] table_row,
    input wire [15:0] table_word             //this row's f (bits 0 - 7), the next row's f (bits 8 - 15)
);

//where the top 1 bit of a 32-bit number is (0 for the number 0)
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
function [4:0] top_bit(input [31:0] v);
    reg [5:0] t;
    begin
        t = top_one({32'd0, v});
        top_bit = t[4:0];
    end
endfunction

//===== A1 FIND =====
reg [31:0] a1_q;
reg [4:0] a1_p;
reg a1_fogged;
wire [31:0] q_or_1 = (q_in == 32'd0) ? 32'd1 : q_in;
always @(posedge clk) begin
    a1_q <= q_or_1;
    a1_p <= top_bit(q_or_1);
    a1_fogged <= fogged_in;
end

//===== A2 ROW =====
wire [31:0] a1_shifted = a1_q << (5'd31 - a1_p);          //the top 1 bit at position 31
wire [4:0] a1_e = 5'd31 - a1_p;                           //which doubling (0 = from the near limit to twice it)
wire a1_beyond = (a1_e > 5'd15);                          //further than the table reaches: the last row
reg [7:0] a2_row, a2_fraction;
reg a2_fogged;
always @(posedge clk) begin
    a2_row <= a1_beyond ? 8'd255 : {a1_e[3:0], ~a1_shifted[30:27]};
    a2_fraction <= a1_beyond ? 8'd0 : ~a1_shifted[26:19];
    a2_fogged <= a1_fogged;
end

//===== A3 TABLE (the one memory here: 256 rows of 16 bits) =====
reg [15:0] rows [0:255];
reg [15:0] a3_word;
reg [7:0] a3_fraction;
reg a3_fogged;
integer init_i;
initial for (init_i = 0; init_i < 256; init_i = init_i + 1) rows[init_i] = 16'd0;      //no fog until it's filled
always @(posedge clk) begin
    if (table_write) rows[table_row] <= table_word;
    a3_word <= rows[a2_row];
    a3_fraction <= a2_fraction;
    a3_fogged <= a2_fogged;
end

//===== A3B HOLD (the table's values in plain registers) =====
reg [15:0] a3b_word;
reg [7:0] a3b_fraction;
reg a3b_fogged;
always @(posedge clk) begin
    a3b_word <= a3_word;
    a3b_fraction <= a3_fraction;
    a3b_fogged <= a3_fogged;
end

//===== A4 PARTS =====
wire [8:0] a3_rest = 9'd256 - {1'b0, a3b_fraction};
wire [16:0] a3_this_part /* synthesis syn_dspstyle = "logic" */;
wire [15:0] a3_next_part /* synthesis syn_dspstyle = "logic" */;
assign a3_this_part = a3b_word[7:0] * a3_rest;
assign a3_next_part = a3b_word[15:8] * a3b_fraction;
//(syn_preserve, 2026-11-16: Gowin moved these two registers forward past A5's add, so one clock held "the table's
// output -> both multiplies -> the add": late by 0.463 ns in build MH's layout 3. They stay here.)
(* syn_preserve = 1 *) reg [16:0] a4_this_part;
(* syn_preserve = 1 *) reg [15:0] a4_next_part;
reg a4_fogged;
always @(posedge clk) begin
    a4_this_part <= a3_this_part;
    a4_next_part <= a3_next_part;
    a4_fogged <= a3b_fogged;
end

//===== A5 AMOUNT =====
wire [16:0] a4_sum = a4_this_part + {1'b0, a4_next_part};
wire [7:0] a4_f8 = a4_sum[15:8];
reg [8:0] a5_amount;                                      //0 .. 256
always @(posedge clk)
    a5_amount <= a4_fogged ? ({1'b0, a4_f8} + {8'd0, a4_f8[7]}) : 9'd0;

//===== the amount waits for the pixels (a plain vector, shifted along: station d at [d x 7]); WAIT - 1 stations (it
//meets its pixels at B1, one clock after they arrive: B0 comes first; and A3B made the A side one longer) =====
// (2026-12-04, timing) it waits as the 64-step amount (0 .. 64), worked out as it goes in: the "+ 2, / 4" used to sit in
// front of the blend's adders on the same clock (the GPU's deepest path, 17 gates, in build H7_r2). The same numbers.
wire [6:0] a5_amount64 = ({1'b0, a5_amount} + 10'd2) >> 2;
reg [(WAIT-1)*7-1:0] wait_amount;
always @(posedge clk) wait_amount <= {wait_amount[(WAIT-2)*7-1:0], a5_amount64};

//===== B0 DIFF, B1 TIMES and B2 ADD, for each pixel i and channel ch (0 = blue, 1 = green, 2 = red: the colour's bytes) =====
reg [PIXELS*32-1:0] b0_pixels, b1_pixels;                         //the colours as they came (for B2)
always @(posedge clk) begin
    b0_pixels <= pixels_in;
    b1_pixels <= b0_pixels;
end
reg b0_split;                                             //(THE SPLIT: 1 = the fog colour is left out of this quad's blend)
always @(posedge clk) b0_split <= split_in;

//the amount in 64 steps (0 .. 64), and the blend without a multiplier
wire [6:0] amount64 = wait_amount[(WAIT-2)*7 +: 7];
function [13:0] mix64(input [7:0] c, input [7:0] f, input [6:0] a);
    if (a[6]) mix64 = {f, 6'd0};
    else mix64 = {6'd0, c} + {6'd0, (a[0] ? f : c)} + {5'd0, (a[1] ? f : c), 1'b0} + {4'd0, (a[2] ? f : c), 2'b00}
                 + {3'd0, (a[3] ? f : c), 3'b000} + {2'd0, (a[4] ? f : c), 4'b0000} + {1'd0, (a[5] ? f : c), 5'b00000};
endfunction
// (2026-12-04, timing) the blend's 7 parts in two halves, so B1 adds 5 and B2 adds 2 + the rounding (it was 7 on B1 and
// only the rounding on B2). mix64_low + mix64_high = mix64 for every input.
function [13:0] mix64_low(input [7:0] c, input [7:0] f, input [6:0] a);
    if (a[6]) mix64_low = 14'd0;
    else mix64_low = {6'd0, c} + {6'd0, (a[0] ? f : c)} + {5'd0, (a[1] ? f : c), 1'b0} + {4'd0, (a[2] ? f : c), 2'b00}
                     + {3'd0, (a[3] ? f : c), 3'b000};
endfunction
function [13:0] mix64_high(input [7:0] c, input [7:0] f, input [6:0] a);
    if (a[6]) mix64_high = {f, 6'd0};
    else mix64_high = {2'd0, (a[4] ? f : c), 4'b0000} + {1'd0, (a[5] ? f : c), 5'b00000};
endfunction

genvar i, ch;
generate
    for (i = 0; i < PIXELS; i = i + 1) begin : pixel
        for (ch = 0; ch < 3; ch = ch + 1) begin : chan
            //(2026-11-17, smaller: the blend in 64 steps, built from adders. It was (fog - colour) x amount, a
            // 10 x 9-bit multiply in logic for each of the 12 channels: 2,800 logic cells in all. Now the amount's
            // 6 bits each pick the fog's channel or the colour's: colour + (a[0] ? fog : colour) + 2 (a[1] ? ..) ...
            // + 32 (a[5] ? ..): weights 1 + 2 + .. + 32 = 63, + the one colour = 64; amount 64 = the fog exactly.)
            wire [7:0] c_b0 = b0_pixels[i * 32 + ch * 8 +: 8];
            wire [7:0] f_b0 = b0_split ? 8'd0 : fog_colour[ch * 8 +: 8];     //(split: colour x (64 - a) alone)
            reg [13:0] b1_low, b1_high;                   //B1: colour x (64 - a) + fog x a, in two halves
            always @(posedge clk) begin
                b1_low <= mix64_low(c_b0, f_b0, amount64);
                b1_high <= mix64_high(c_b0, f_b0, amount64);
            end
            wire [13:0] rounded = b1_low + b1_high + 14'd32;
            reg [7:0] b2_c;                               //B2: / 64 (its own register; the output is plain wires)
            always @(posedge clk) b2_c <= rounded[13:6];
            assign pixels_out[i * 32 + ch * 8 +: 8] = b2_c;
        end
        reg [7:0] b2_alpha;                               //alpha as it was
        always @(posedge clk) b2_alpha <= b1_pixels[i * 32 + 24 +: 8];   //(b1_pixels: the colours one clock after B0)
        assign pixels_out[i * 32 + 24 +: 8] = b2_alpha;
    end
endgenerate

//===== THE SPLIT's two extra numbers (2026-11-18), on the same clocks as the colours: B1 the sum, B2 / 64 =====
//the fog's own part: fog x a (mix64 with the colour 0); the grey: 255 x (64 - a) (mix64 with the fog 0)
reg [13:0] b1_term_r, b1_term_g, b1_term_b, b1_grey;
reg [7:0] b2_term_r, b2_term_g, b2_term_b, b2_grey;
wire [13:0] term_r_rounded = b1_term_r + 14'd32;
wire [13:0] term_g_rounded = b1_term_g + 14'd32;
wire [13:0] term_b_rounded = b1_term_b + 14'd32;
wire [13:0] grey_rounded = b1_grey + 14'd32;
always @(posedge clk) begin
    b1_term_r <= mix64(8'd0, fog_colour[23:16], amount64);
    b1_term_g <= mix64(8'd0, fog_colour[15:8], amount64);
    b1_term_b <= mix64(8'd0, fog_colour[7:0], amount64);
    b1_grey <= mix64(8'd255, 8'd0, amount64);
    b2_term_r <= term_r_rounded[13:6];
    b2_term_g <= term_g_rounded[13:6];
    b2_term_b <= term_b_rounded[13:6];
    b2_grey <= grey_rounded[13:6];
end
assign term_out = {b2_term_r, b2_term_g, b2_term_b};
assign grey_out = b2_grey;

endmodule
