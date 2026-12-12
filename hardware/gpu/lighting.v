// lighting.v
// THE LIGHT UNIT (2026-11-13): works out each corner's LIT colour, alongside projection's stations (it moves on the
// same "advance"; one corner every third move since 2026-11-17: THE TIMETABLE below). The math is
// test/lighting/light_model.py, number for number; the plan is docs/GPU_lighting_fog_plan.md.
//
//   lit colour = corner colour x ( ambient + the sum over the 2 suns of  sun colour x max(0, normal . sun direction)
//                                  + the 2 lamps' amounts )
//               (each of red, green, blue; at most 255; alpha kept). An UNLIT corner keeps its colour.
//
// The normal is first TURNED with the object (the MATRIX's 3 x 3 turn part x the normal x the normal scale, so it
// points the right way in camera space and has length 1 again).
//
// THE TIMETABLE (2026-11-17, the chip was too full: the unit shares its hardware between moves).
// A corner enters at most every THIRD move (projection's "phase": 0, 1, 2, 0, ...; a corner enters only on a phase-0
// move), so behind every corner there are two empty places, and the unit uses them: the turn's three ROWS go through
// ONE row of hardware on three moves in a row, the two suns through one sun path, the two lamps through one lamp unit.
// Counting moves from the one that puts the corner in (move 1), what is LOADED on each move:
//   1, 2, 3     TURN      row 0, 1, 2 of the turn x the normal (3 multiplies a move; the row comes in as turn_row)
//   2, 3, 4     ROW       the row's sum, shrunk to 16,384 = 1.0 (/ 2^11), held to 27 bits
//   3, 4, 5     SCALE     x the normal scale (27 x 33 bits)
//   4, 5, 6     SHRINK    / 2^16, held to 16 bits: the turned normal's part 0, 1, 2 (then kept: h0, h1, h2)
//   7, 8        DOTS      the turned normal x sun 0's direction, then sun 1's
//   8, 9        FACING    the 3 products added, / 2^14, held to 0 .. 16,384 (no light from behind); it waits 11 moves
//   20, 21      COLOURED  sun colour (as 0 - 256) x facing, for red, green, blue (sun 0, then sun 1)
//   21, 22      SUNS      ambient x 16,384 + sun 0, then + sun 1
//   5, 6, 7     the lamp unit (lamp_light3.v, 17 stations) takes the corner's position: on move 5 for THE CAMERA
//               (shine: see below), on move 6 for lamp 0, on move 7 for lamp 1
//   7, 8, 9       ... and the turned normal;   its amounts come out on move 22 (lamp 0) and 23 (lamp 1)
//   23, 24      TOTAL     the suns' amount + lamp 0, then + lamp 1
//   25          TIMES     the corner's colour x the total (red, green, blue)
//   26          ROUND     + a half, / 2^22, at most 255; alpha back on; or the colour as it was (unlit). It stays
//                         3 moves (the lit colour)
//   29          OUT       the lit colour + the highlight (shine), at most 255: colour_out
// (2026-11-18, for shine: the lamps go through the lamp unit ONE MOVE LATER than before (6 and 7, were 5 and 6), the
//  suns' facing waits 11 moves (was 10), SUNS and TOTAL are one move later. TIMES and ROUND are where they were: they
//  had a move to spare. The answer leaves on move 29, was 26: projection's line is 29 stations long for it.)
//
// SHINE (2026-11-18): A HIGHLIGHT PER CORNER, added to the lit colour. The math is test/lighting/shine_model.py,
// number for number; the plan is docs/GPU_clipping_shine_plan.md part 2. For each of the 4 lights (2 suns, 2 lamps):
//     V = the direction from the corner to the camera, L = the direction to the light (both length 1), N = the normal
//     mirror    = 2 (N.L)(N.V) - (L.V)        (0 when the corner faces away from the light, held to 0 .. 1)
//     highlight = the triangle's shine TABLE at "mirror" (512 rows, blended between two rows by 5 bits)
//     colour   += highlight x (the lamp's fade) x the light's colour x the kind's strength       (at most 255)
// A triangle carries a shine KIND (2 bits, from the SHINE command): 0 = none, 1 - 3 = a table + a strength each,
// which the program writes through the SHINE_TABLE register. Kind 0 adds exactly nothing: the strength counts as 0.
// An UNLIT corner has no shine (its kind is taken as 0), so the clipper's pieces, which come back unlit with the
// highlight already in their colours, go through untouched.
// On a TEXTURED triangle the highlight is simply part of the corner's colour, so the texture MULTIPLIES it (a dark
// texel dims the highlight). That is the cheap way, for now: the right way (the highlight added after the texture)
// needs a second colour carried to the back half.
// WHERE IT IS WORKED OUT (what is LOADED on each move; "sun lane" and "lamp lane" are two copies of the small path
// from the mirror to the highlight, because 4 lights do not fit through one path in the 3 moves a corner has):
//   5 - 17      V         the lamp unit's third use: the "lamp" at 0, 0, 0 = the camera. Its direction comes out on
//                         move 17 (kept on move 18: v), its facing on move 18 = N.V (rounded, kept on move 19: nv)
//   18, 19      L         lamp 0's, then lamp 1's direction, out of the lamp unit (a sun's L is its setting)
//   19, 20      L.V       3 multiplies each: sun 0 and lamp 0, then sun 1 and lamp 1; added on moves 20, 21
//   20, 21      MIRROR    (N.L) x (N.V): the suns' N.L is the facing that waited, a lamp's comes out of the lamp unit
//   21, 22      TABLE     2 x that / 2^13 - L.V, held to 0 .. 16,384 -> the row of the kind's table (one block-RAM
//                         memory with two reading places: place A the sun lane, place B the lamp lane)
//   22, 23      STEP      the next row - this row (the table's answer goes straight into registers: a block RAM's
//                         answer comes late in the clock)
//   23, 24      BLEND     this row + the step x the 5 bits under the row / 32: the highlight, 0 .. 256
//   24, 25      sun lane:  x the sun's colour (red, green, blue)      lamp lane: x the lamp's fade, / 256
//   25, 26      lamp lane: x the lamp's colour
//   26, 27      SUM       sun 0 + sun 1 + lamp 0;  + lamp 1            (per channel; each product's top 12 bits;
//                         plain adders in a row)
//   28          STRENGTH  the sum x the kind's strength (0 - 256)
//   29          OUT       + a half, / 2^11, at most 255: added to each of red, green, blue of the lit colour
// WHAT IS SHARED: the inverse square root and the whole lamp unit (V is its third use), the sun direction pick, the
// suns' waiting facing, the lamps' facing and fade. NEW: 3 multiplies in the lamp unit (the direction), 6 for L.V,
// 2 for the mirror, 2 + 7 small ones (the blend, the fade, the colours), 3 for the strength, the table (2 block RAMs).
// The lamp's colour amount is loaded on moves 24 and 25 (lamp 0's, lamp 1's) for the products on moves 25 and 26.
// SHINE'S MULTIPLIES ARE ON DSP BLOCKS (23 more, none in logic), as Gowin built them on 2026-11-18 (tools/dsp_cells.py):
// the direction (3), the mirror (2), the blend (2), the fade (1), the colours (6) and the strength (3) each a plain
// multiply; the two L.V sums each a chain of 3 blocks (cascade), the same shape as the suns' DOTS. None accumulates.
// PROVEN, not assumed: tools/part_netlist_check.py equal lighting (52,000 corners of every shine kind + 400,000 random
// clocks): 0 of 832,574 clocks different; lamp_light3: 0 of 331,499; projection: 0 of 355,291. Run it again after
// any change here: both DSP traps of this week were in this unit.
// "at[j]" says which move this is for the corner that came in last: at[0] = its move 1, 4, 7, ...; at[1] = 2, 5,
// 8, ...; at[2] = 3, 6, 9, ... (so "move 5" is at[1], "move 22" is at[0]).
// WHAT MUST HOLD STILL: the normal for moves 1 - 3; the colour and the lit switch are read on move 1; the normal
// scale is read on moves 3 - 5 (projection takes no new MATRIX while a corner is in its stations 1 - 4); the
// position comes in one part a move: X on move 3, Y on move 4, Z on move 5 (projection's station 2, one row a move).
//
// NUMBERS: normal parts 10-bit signed (512 = 1.0); turn entries Q16.16 (their bottom 27 bits, as projection.v);
// normal scale Q16.16; directions 16-bit signed (16,384 = 1.0, pointing toward the light, camera space);
// colours 0 - 255 (a light's 255 counts as exactly 1.0: v + v / 128).
//
// The SETTINGS (ambient, suns, lamps) must not change while a corner is in projection's stations 1 - 26 (projection
// makes sure of that). The ambient's "as an amount" value (255 -> 256) is worked out into a register on every clock.
//
// THE SMALL MULTIPLIES (sun colour x facing: 9 x 15 bits; colour x total: 8 x 25 bits) are on DSP blocks since
// 2026-11-17 (6 blocks; the DSP blocks are no longer the scarce thing, logic cells are): built from logic they were
// ~1,100 adder cells and ~480 flip-flops (each in two or four pieces + their sums). The turn and the scale went from
// 12 blocks to 4 on the same day, so the unit uses fewer blocks than before. Every multiply is whole, in one block,
// with a register after it (no chains of blocks: the 2026-11-15 trap).
//
// REFLECTIONS (2026-11-20): reflect_uv.v, a part of its own inside this unit, works out each corner's u, v in the
// SURROUNDINGS PICTURE (the dual-paraboloid map since 2026-11-21) from what shine already has: the turned normal N (taken on move 8: h0, h1,
// h2), V (v_x, v_y, v_z: loaded on move 18) and N.V (nv: loaded on move 19), and the program's FRAME (3 x 3) and the
// picture's size (settings, from projection's REFLECT SETUP). Its answer, reflect_u / reflect_v, is loaded on move 35.
// (2026-11-21) For the triangle's choice of the picture's half it also takes reflect_tag: which corner of its triangle
// the corner on move 34 is (projection's tag, read on move 35).
// It is worked out for EVERY corner (lit or not, reflective or not: it costs nothing more); projection uses it only
// for a reflective triangle. It moves on its own copy of "advance" (advance_more[3]).
module lighting #(
    parameter MORE = 0                      //1 = advance_more is connected (projection); 0 = it is made here from
                                            //  advance_b (the tests of this part alone)
) (
    input wire clk,
    input wire [1:0] phase_in,              //projection's phase (0, 1, 2, 0, ...: it steps on every move); a corner
                                            //  enters only on a phase-0 move
    input wire advance_a,                   //projection's line moves: its COPY for moves 1 - 9 here, and its copy
    input wire advance_b,                   //  for the rest + the lamp unit (always equal; 2 copies so no one wire
                                            //  reaches every register: timing rule 4, 2026-11-13)
    input wire [3:0] advance_more,          //(2026-11-18) 3 MORE copies of the same "advance", for parts of what
                                            //  advance_b steered alone: with shine it had 1,431 loads (build
                                            //  SH_r2rep), the widest signal in the design. [0] the lamp unit and
                                            //  what feeds it, [1] shine's mirror and tables, [2] the lamps' fade and
                                            //  the colours. advance_b keeps the rides and the last stations.
                                            //  (2026-11-20) [3] reflections (reflect_uv.v)

    //===== The corner (see WHAT MUST HOLD STILL) =====
    input wire [29:0] normal_in,            //x, y, z at bits 0, 10, 20 (10-bit signed, 512 = 1.0)
    input wire [31:0] colour_in,            //0xAARRGGBB
    input wire lit_in,                      //1 = light it; 0 = keep its colour
    input wire [1:0] shine_in,              //(2026-11-18) the triangle's shine kind: 0 = none, 1 - 3 (read on move 1,
                                            //  as the colour; an unlit corner gets no shine whatever this says)
    input wire [31:0] normal_scale_in,      //Q16.16
    input wire [80:0] turn_row,             //row "phase_in" of the turn: its 3 entries' bottom 27 bits (Q11.16),
                                            //  column c at bits 27 x c

    //===== The settings =====
    input wire [23:0] ambient,              //0xRRGGBB
    input wire [191:0] sun_directions,      //sun k's x, y, z (16-bit signed each) at bits 48 x k
    input wire [95:0] sun_colours,          //sun k's 0xRRGGBB at bits 24 x k

    //===== The 2 LAMPS (2026-11-15; docs/LAMPS_JOIN_PLAN.md) =====
    input wire signed [31:0] position_part, //the corner's camera-space position (Q16.16), one part a move: X on the
                                            //  corner's move 3, Y on move 4, Z on move 5 (projection's station 2)
    input wire [191:0] lamp_positions,      //lamp k's x, y, z (Q16.16, camera space) at bits 96 x k + 0 / 32 / 64
    input wire [47:0] lamp_colours,         //lamp k's 0xRRGGBB at bits 24 x k (0 = off: it adds nothing)
    input wire [7:0] lamp_ranges,           //lamp k's table range r (-8 .. 7) at bits 4 x k
    input wire [1:0] lamp_table_write,      //bit k = 1 for one clock: lamp k's row lamp_table_row = lamp_table_word
    input wire [7:0] lamp_table_row,
    input wire [15:0] lamp_table_word,

    //===== SHINE's tables and strengths (2026-11-18; from the SHINE_TABLE register, gpu_registers.v) =====
    //Written only while no lit triangle is being drawn, as the lamps' tables.
    input wire [1:0] shine_table_write,     //for one clock: bit 0 = 1: a table row (kind = shine_table_row's bits 10 - 9,
                                            //  row = bits 8 - 0) = shine_table_word (this row's highlight in bits 7 - 0,
                                            //  the next row's in bits 15 - 8); bit 1 = 1: that kind's STRENGTH =
                                            //  shine_table_word's bits 7 - 0
    input wire [10:0] shine_table_row,
    input wire [15:0] shine_table_word,

    //===== REFLECTIONS (2026-11-20): the settings (from projection; unchanged while a corner is in moves 8 - 35) =====
    input wire [143:0] reflect_frame,       //the picture's frame: 3 x 3, Q1.14, row i column j at bits 16 x (3 i + j)
    input wire [3:0] reflect_log2s,         //log2 of the picture's height (= one half's width) in texels
    input wire [1:0] reflect_tag,           //(2026-11-21) which corner of its triangle the corner on move 34 is

    //===== Loaded on the corner's move 29 (26 before shine, 2026-11-18) =====
    output reg [31:0] colour_out,
    //===== (2026-11-20) Loaded on the corner's move 35: its u, v in the surroundings picture (1/256 texel) =====
    output wire [18:0] reflect_u,             //(19 bits since 2026-11-21: the picture is two halves wide)
    output wire [17:0] reflect_v
);

//===== Which move this is (see "at[j]" above): one copy for each copy of "advance" =====
//(3 registers, one of them 1: at[j] = "phase_in is j"; kept here so that every pick below starts at a register)
reg [2:0] at_a = 3'b001, at_b = 3'b001;
wire [2:0] at_next = {phase_in == 2'd1, phase_in == 2'd0, phase_in == 2'd2};     //phase_in after this move
always @(posedge clk) begin
    if (advance_a) at_a <= at_next;
    if (advance_b) at_b <= at_next;
end
//the 3 more copies of "advance", each with its own "which move" registers (always equal to advance_b and at_b)
wire [3:0] adv_g = MORE ? advance_more : {4{advance_b}};
(* syn_preserve = 1 *) reg [2:0] at_g0 = 3'b001;
(* syn_preserve = 1 *) reg [2:0] at_g1 = 3'b001;
(* syn_preserve = 1 *) reg [2:0] at_g2 = 3'b001;
always @(posedge clk) begin
    if (adv_g[0]) at_g0 <= at_next;
    if (adv_g[1]) at_g1 <= at_next;
    if (adv_g[2]) at_g2 <= at_next;
end

//===== Small helpers =====
//a light's colour value 0 - 255 as an amount where 256 = 1.0 (255 -> 256)
function [8:0] amount_of(input [7:0] v);
    amount_of = {1'b0, v} + {8'd0, v[7]};
endfunction

//hold a number between two limits
function signed [26:0] hold27(input signed [39:0] v);
    hold27 = (v > 40'sd67108863) ? 27'sd67108863 : (v < -40'sd67108864) ? -27'sd67108864 : v[26:0];
endfunction
function signed [15:0] hold16(input signed [59:0] v);
    hold16 = (v > 60'sd32767) ? 16'sd32767 : (v < -60'sd32768) ? -16'sd32768 : v[15:0];
endfunction
function [14:0] hold_facing(input signed [34:0] v);      //0 .. 16,384
    hold_facing = (v < 35'sd0) ? 15'd0 : (v > 35'sd16384) ? 15'd16384 : v[14:0];
endfunction

//the 3 products of a row, added and shrunk (ROW's work)
function signed [26:0] row_of(input signed [36:0] a, input signed [36:0] b, input signed [36:0] c);
    reg signed [38:0] sum;
    begin
        sum = a + b + c;
        row_of = hold27(sum >>> 11);
    end
endfunction

//ROUND's work for one channel: + a half, / 2^22, at most 255
function [7:0] round_channel(input [32:0] t);
    reg [32:0] r;
    begin
        r = (t + 33'd2097152) >> 22;
        round_channel = (r > 33'd255) ? 8'd255 : r[7:0];
    end
endfunction

wire signed [9:0] nx = normal_in[9:0];
wire signed [9:0] ny = normal_in[19:10];
wire signed [9:0] nz = normal_in[29:20];

//===== The corner's colour and its lit switch wait for the total =====
//(delay_lut: LUT memories; the number written on a move comes out DELAY moves later, as DELAY registers in a row
//would give it.) Written on move 1; out after 24 moves (16 + 8): s24_ride, read by TIMES (move 25); one register
//more: s25_ride, read by ROUND (move 26).
//(2026-11-18) The shine KIND rides with them (2 more bits: the LUT memories had 3 bits to spare). An unlit corner's
//kind is 0.
wire [1:0] kind_in = lit_in ? shine_in : 2'd0;
wire [34:0] s16_ride, s24_ride;                      //{shine kind, lit, colour}
reg [34:0] s25_ride;
delay_lut #(.WIDTH(35), .DELAY(16), .START(0)) ride_1_16 (.clk(clk), .advance(advance_a), .in({kind_in, lit_in, colour_in}), .out(s16_ride));
delay_lut #(.WIDTH(35), .DELAY(8), .START(1)) ride_17_24 (.clk(clk), .advance(advance_b), .in(s16_ride), .out(s24_ride));
always @(posedge clk) if (advance_b) s25_ride <= s24_ride;

//===== Moves 1 - 6: THE TURNED NORMAL, one row of the turn a move (row 0, then 1, then 2) =====
reg signed [36:0] p0, p1, p2;            //TURN: the row's entry 0 / 1 / 2 x the normal's x / y / z
reg signed [26:0] sum;                   //ROW
reg signed [59:0] scaled;                //SCALE
reg signed [15:0] n;                     //SHRINK: the turned normal's part 0 (loaded on move 4), 1 (move 5), 2 (move 6)
reg signed [15:0] h0, h1, h2;            //the parts kept: h0 loaded on move 5, h1 on 6, h2 on 7 (each stays 3 moves)
always @(posedge clk) begin
    if (advance_a) begin
        p0 <= $signed(turn_row[26:0]) * nx;
        p1 <= $signed(turn_row[53:27]) * ny;
        p2 <= $signed(turn_row[80:54]) * nz;
        sum <= row_of(p0, p1, p2);
        scaled <= sum * $signed({1'b0, normal_scale_in});
        n <= hold16(scaled >>> 16);
        if (at_a[1]) h0 <= n;            //move 5
        if (at_a[2]) h1 <= n;            //move 6
        if (at_a[0]) h2 <= n;            //move 7
    end
end
//the whole turned normal, for the suns and the lamps: on move 7 (sun 0, lamp 0) part 2 is still in "n"; on move 8
//(sun 1, lamp 1) it is in h2
wire signed [15:0] turned_x = h0;
wire signed [15:0] turned_y = h1;
wire signed [15:0] turned_z = at_a[0] ? n : h2;

//===== Moves 7 - 9: ONE SUN PATH FOR BOTH SUNS (2 suns: the user's call, were 4) =====
//(the settings still carry 4 suns: suns 2 and 3 are not used; light_model.py's SUNS = 2)
wire [47:0] sun_dir = at_a[0] ? sun_directions[47:0] : sun_directions[95:48];
reg signed [31:0] sd0, sd1, sd2;         //DOTS: turned normal x / y / z x the sun's direction x / y / z
reg [14:0] sun_facing;                   //FACING: 0 .. 16,384 (sun 0's loaded on move 8, sun 1's on move 9)
always @(posedge clk) begin
    if (advance_a) begin
        sd0 <= turned_x * $signed(sun_dir[15:0]);
        sd1 <= turned_y * $signed(sun_dir[31:16]);
        sd2 <= turned_z * $signed(sun_dir[47:32]);
        sun_facing <= hold_facing((sd0 + sd1 + sd2) >>> 14);
    end
end
//the facing waits 11 moves, so that the suns' amounts are ready just when the lamps' are (15 bits wait; before
//2026-11-17 the three channels' sums waited instead: 75 bits). (11 since 2026-11-18, was 10: the lamps are one move
//later. Shine's MIRROR reads the same waiting facing on the same two moves.)
wire [14:0] facing_late;                 //sun 0's for move 20, sun 1's for move 21
delay_lut #(.WIDTH(15), .DELAY(11), .START(2)) wait_facing (.clk(clk), .advance(advance_b), .in(sun_facing), .out(facing_late));

//===== The 2 lamps: ONE LAMP UNIT FOR BOTH (lamp_light3.v, lamps math v3: 17 stations) =====
//The position's parts are kept as they come (px loaded on move 3, py on 4, pz on 5).
//THREE USES A CORNER since 2026-11-18 (every move of the lamp unit is used now):
//   move 5   THE CAMERA, for shine: a "lamp" at 0, 0, 0, so to_lamp = - the corner's position = the way to the
//            camera. What the unit makes of it: its direction = V, its facing = N.V. Its amounts are not used.
//            (Z is still on position_part on this move.)
//   move 6   lamp 0          move 7   lamp 1        (one move later than before shine)
//The turned normal goes in two moves after the position (moves 7, 8, 9). Each setting is picked for the move on
//which the unit reads it.
//TWO THINGS MOVE ON before the third use reads them: px is loaded again on move 6 (the next corner's X), so a copy
//(px_late, loaded on move 6 with the X that is leaving) serves move 7; the turned normal's part 0 (h0) is loaded
//again on move 8, so on move 9 the unit keeps the x it took on move 8 (keep_normal_x).
reg signed [31:0] px, py, pz;
reg signed [31:0] px_late;
always @(posedge clk) begin
    if (adv_g[0]) begin
        if (at_g0[2]) px <= position_part;        //move 3
        if (at_g0[0]) py <= position_part;        //move 4
        if (at_g0[1]) pz <= position_part;        //move 5
        if (at_g0[2]) px_late <= px;              //move 6: this corner's X (px takes the next corner's on this move)
    end
end
wire [22:0] lamp_amt_r, lamp_amt_g, lamp_amt_b;       //lamp 0's amounts for move 23, lamp 1's for move 24
wire signed [15:0] lamp_dir_x, lamp_dir_y, lamp_dir_z; //the unit's direction: V for move 18, lamp 0's L for 19, lamp 1's for 20
wire [14:0] lamp_facing;                              //its facing: N.V for move 19, lamp 0's N.L for 20, lamp 1's for 21
wire lamp_facing_round;
wire [8:0] lamp_fade_late;                            //its fade: lamp 0's for move 24, lamp 1's for move 25
//(2026-12-04) each lamp's colour amounts c + c[7] (9 bits each), kept in registers so the add is not on the lamp
//unit's multiplier path. The colours are set from the CPU between frames; the amounts follow one clock later.
reg [53:0] lamp_amounts;
always @(posedge clk)
    lamp_amounts <= {amount_of(lamp_colours[47:40]), amount_of(lamp_colours[39:32]), amount_of(lamp_colours[31:24]),
                     amount_of(lamp_colours[23:16]), amount_of(lamp_colours[15:8]), amount_of(lamp_colours[7:0])};
lamp_light3 lamp_unit (
    .clk(clk), .advance(adv_g[0]), .valid_in(1'b0),
    .corner_x(at_g0[0] ? px_late : px), .corner_y(py), .corner_z(at_g0[1] ? position_part : pz),
    .normal_x(turned_x), .normal_y(turned_y), .normal_z(turned_z), .keep_normal_x(at_g0[2]),      //(kept on move 9)
    .lamp_x(at_g0[1] ? 32'd0 : at_g0[2] ? lamp_positions[31:0] : lamp_positions[127:96]),         //read on moves 5 / 6 / 7
    .lamp_y(at_g0[1] ? 32'd0 : at_g0[2] ? lamp_positions[63:32] : lamp_positions[159:128]),
    .lamp_z(at_g0[1] ? 32'd0 : at_g0[2] ? lamp_positions[95:64] : lamp_positions[191:160]),
    .lamp_amount(at_g0[1] ? lamp_amounts[26:0] : lamp_amounts[53:27]),             //read on moves 20 / 21
    .range(at_g0[0] ? lamp_ranges[3:0] : lamp_ranges[7:4]),                        //read on moves 13 / 14
    .table_write(lamp_table_write[0] | lamp_table_write[1]), .table_which(lamp_table_write[1]),
    .read_which(at_g0[2]), .table_row(lamp_table_row), .table_word(lamp_table_word),      //read on moves 14 / 15
    .amount_red(lamp_amt_r), .amount_green(lamp_amt_g), .amount_blue(lamp_amt_b), .valid_out(),
    .direction_x(lamp_dir_x), .direction_y(lamp_dir_y), .direction_z(lamp_dir_z),
    .facing(lamp_facing), .facing_round(lamp_facing_round), .fade_late(lamp_fade_late)
);

//==================================================================================================================
//  SHINE (2026-11-18): the highlight per corner. See SHINE in the header for the formula and the moves.
//==================================================================================================================
//===== The shine kind where it is needed: for the table on moves 21 - 22, for the strength on move 28 =====
//(s16_ride shows the kind on move 17; three registers bring it to move 20, where it is kept for 3 moves)
reg [1:0] kind_18, kind_19, kind_20;
reg [1:0] kind_table;                    //loaded on move 20: the kind whose table moves 21 and 22 read
//the 3 strengths the program set (kind 0 has none: it counts as 0). Plain named registers, not a list.
reg [7:0] strength_1 = 8'd0, strength_2 = 8'd0, strength_3 = 8'd0;
always @(posedge clk) begin
    if (shine_table_write[1]) begin
        if (shine_table_row[10:9] == 2'd1) strength_1 <= shine_table_word[7:0];
        if (shine_table_row[10:9] == 2'd2) strength_2 <= shine_table_word[7:0];
        if (shine_table_row[10:9] == 2'd3) strength_3 <= shine_table_word[7:0];
    end
end
reg [1:0] kind_27;                       //the kind of the corner on its move 27 (s25_ride shows it on move 26)
reg [8:0] strength_amt;                  //loaded on move 27: its strength as an amount (255 -> 256), 0 for kind 0
reg shine_on_28;                         //loaded on move 27: the corner has a shine kind (not 0)
always @(posedge clk) begin
    if (adv_g[1]) begin
        kind_18 <= s16_ride[34:33];
        kind_19 <= kind_18;
        kind_20 <= kind_19;
        if (at_g1[1]) kind_table <= kind_20;                                   //move 20
        kind_27 <= s25_ride[34:33];
        shine_on_28 <= (kind_27 != 2'd0);
        strength_amt <= amount_of((kind_27 == 2'd1) ? strength_1 : (kind_27 == 2'd2) ? strength_2 :
                                  (kind_27 == 2'd3) ? strength_3 : 8'd0);
    end
end

//===== V and N.V, kept for the 3 moves the lanes read them =====
reg signed [15:0] v_x, v_y, v_z;         //V: loaded on move 18 (the lamp unit's direction for the camera)
reg [14:0] nv;                           //N.V: loaded on move 19: the camera's facing, rounded to the nearest
always @(posedge clk) begin
    if (adv_g[1]) begin
        if (at_g1[2]) begin v_x <= lamp_dir_x;  v_y <= lamp_dir_y;  v_z <= lamp_dir_z; end      //move 18
        if (at_g1[0]) nv <= lamp_facing + {14'd0, lamp_facing_round};                           //move 19
    end
end

//===== Moves 19 - 21: L.V for a sun and a lamp at a time, and (N.L) x (N.V) =====
//(sun_dir is sun 0's direction on moves 19, 22, ... and sun 1's on move 20: the pick the DOTS above use on moves
//7 and 8, read again 12 moves later. The lamp unit's direction is lamp 0's L on move 19 and lamp 1's on move 20.)
//Every multiply is whole, in one block, with a register after it; the sums are plain adders after the registers.
reg signed [31:0] sv_0, sv_1, sv_2;      //the sun's direction x / y / z x V's
reg signed [31:0] lv_0, lv_1, lv_2;      //the lamp's
reg signed [17:0] sun_lv, lamp_lv;       //L.V (16,384 = 1.0): loaded on moves 20, 21
wire signed [33:0] sv_sum = sv_0 + sv_1 + sv_2;
wire signed [33:0] lv_sum = lv_0 + lv_1 + lv_2;
reg [29:0] sun_nn, lamp_nn;              //(N.L) x (N.V): loaded on moves 20, 21
reg sun_away, lamp_away;                 //N.L is 0: the corner does not face the light, no highlight
always @(posedge clk) begin
    if (adv_g[1]) begin
        sv_0 <= $signed(sun_dir[15:0]) * v_x;
        sv_1 <= $signed(sun_dir[31:16]) * v_y;
        sv_2 <= $signed(sun_dir[47:32]) * v_z;
        lv_0 <= lamp_dir_x * v_x;
        lv_1 <= lamp_dir_y * v_y;
        lv_2 <= lamp_dir_z * v_z;
        sun_lv <= sv_sum[31:14];
        lamp_lv <= lv_sum[31:14];
        sun_nn <= facing_late * nv;
        lamp_nn <= lamp_facing * nv;
        sun_away <= (facing_late == 15'd0);
        lamp_away <= (lamp_facing == 15'd0);
    end
end

//===== Moves 21, 22: MIRROR and the TABLE =====
//mirror = 2 (N.L)(N.V) - L.V = the product / 2^13 - L.V, held to 0 .. 16,384; 0 when the corner faces away
function [14:0] mirror_of(input [29:0] product, input signed [17:0] lv, input away);
    reg signed [19:0] m;
    begin
        m = $signed({3'd0, product[29:13]}) - lv;
        mirror_of = (away || m < 20'sd0) ? 15'd0 : (m > 20'sd16384) ? 15'd16384 : m[14:0];
    end
endfunction
wire [14:0] sun_mirror = mirror_of(sun_nn, sun_lv, sun_away);
wire [14:0] lamp_mirror = mirror_of(lamp_nn, lamp_lv, lamp_away);
//the row = mirror / 32 (0 .. 511) and the 5 bits under it; mirror = 16,384 exactly is the top row, all the way to
//its "next" (the model's frac = 32)
wire [8:0] sun_row = sun_mirror[14] ? 9'd511 : sun_mirror[13:5];
wire [8:0] lamp_row = lamp_mirror[14] ? 9'd511 : lamp_mirror[13:5];
reg [5:0] sun_part, lamp_part;           //how far toward the next row, 0 .. 32 (loaded on moves 21, 22)
//THE TABLES: 4 x 512 rows of 16 bits in ONE memory, the kind in the top 2 address bits (kind 0's quarter is never
//used): texel_ram.v, the memory with TWO PLACES that work at the same time (Gowin's block RAM with two places,
//tested as Gowin builds it; 2,048 x 16 bits = 2 blocks). Place A reads for the sun lane, or WRITES a row for the
//program; place B reads for the lamp lane. A row is written only while no lit triangle is being drawn (as the
//lamps' tables), so a write never meets a read that counts.
wire [15:0] sun_word, lamp_word;         //the row's highlight (bits 7 - 0) and the next row's (15 - 8)
texel_ram #(.ADDRESS_BITS(11)) shine_rows (
    .clk(clk),
    .a_use(shine_table_write[0] || adv_g[1]), .a_write(shine_table_write[0]),
    .a_address(shine_table_write[0] ? shine_table_row : {kind_table, sun_row}),
    .a_texel_in(shine_table_word), .a_texel(sun_word),
    .b_use(adv_g[1]), .b_write(1'b0), .b_address({kind_table, lamp_row}), .b_texel_in(16'd0), .b_texel(lamp_word)
);

//===== Moves 22, 23: STEP: the next row - this row; this row and the part wait one move =====
reg signed [8:0] sun_step, lamp_step;
reg [7:0] sun_this, lamp_this;
reg [5:0] sun_part_late, lamp_part_late;
//===== Moves 23, 24: BLEND: this row + step x part / 32; 255 counts as 256 =====
//(the same number as the model's (this x (32 - part) + next x part) >> 5: one small multiply instead of two)
wire signed [15:0] sun_step_part, lamp_step_part;
assign sun_step_part = sun_step * $signed({1'b0, sun_part_late});
assign lamp_step_part = lamp_step * $signed({1'b0, lamp_part_late});
function [8:0] blend_of(input [7:0] this_row, input signed [15:0] step_part);
    reg signed [15:0] sum;
    begin
        sum = $signed({3'd0, this_row, 5'd0}) + step_part;       //never below 0, at most 255 x 32
        blend_of = {1'b0, sum[12:5]} + {8'd0, sum[12]};          //the 8 bits, and 255 -> 256
    end
endfunction
//(2026-12-04) sun_high is KEPT a plain register (syn_preserve): Gowin used to fold it into the shine multiplier block
//as its input register, so H15's second-worst GPU path ran the step multiply -> the blend add -> across the chip to
//that block (0.7 ns setup + 2.2 ns wire, -0.785 ns). Now the block is the usual form: register -> multiply -> register.
(* syn_preserve = 1 *) reg [8:0] sun_high;     //the highlight 0 .. 256: loaded on move 23
reg [8:0] lamp_high;                           //loaded on move 24

//===== Moves 24, 25: the lamp's highlight x its fade =====
wire [17:0] lamp_faded_now;
assign lamp_faded_now = lamp_high * lamp_fade_late;
reg [8:0] lamp_faded;                    //0 .. 256
always @(posedge clk) begin
    if (adv_g[2]) begin
        sun_part <= sun_mirror[14] ? 6'd32 : {1'b0, sun_mirror[4:0]};
        lamp_part <= lamp_mirror[14] ? 6'd32 : {1'b0, lamp_mirror[4:0]};
        sun_step <= $signed({1'b0, sun_word[15:8]}) - $signed({1'b0, sun_word[7:0]});
        lamp_step <= $signed({1'b0, lamp_word[15:8]}) - $signed({1'b0, lamp_word[7:0]});
        sun_this <= sun_word[7:0];
        lamp_this <= lamp_word[7:0];
        sun_part_late <= sun_part;
        lamp_part_late <= lamp_part;
        sun_high <= blend_of(sun_this, sun_step_part);
        lamp_high <= blend_of(lamp_this, lamp_step_part);
        lamp_faded <= lamp_faded_now[16:8];
    end
end

//===== Moves 18 - 25, for each channel ch (0 red, 1 green, 2 blue) =====
//(every number has its own named register, made by the generate loop, never a list: Gowin merged the first
//version's lists into "register RAM", the known trap, tools/ram_check.py)
genvar ch;
generate
    for (ch = 0; ch < 3; ch = ch + 1) begin : colour
        reg [8:0] ambient_amt;               //the ambient as an amount (worked out on every clock)
        always @(posedge clk) ambient_amt <= amount_of(ambient[8 * (2 - ch) +: 8]);
        reg [8:0] sun_amt;                   //the sun's colour as an amount: sun 0's loaded on move 19, sun 1's on 20
                                             //   (and again sun 0's on move 22, sun 1's on 23: shine reads those)
        reg [23:0] sun_c;                    //COLOURED: x the facing
        reg [24:0] suns;                     //SUNS: move 21: ambient x 16,384 + sun 0; move 22: + sun 1
        wire [22:0] lamp_now = (ch == 0) ? lamp_amt_r : (ch == 1) ? lamp_amt_g : lamp_amt_b;
        reg [24:0] total;                    //TOTAL: move 23: the suns + lamp 0; move 24: + lamp 1; then it stays
                                             //   until TIMES has read it (at most 7 x 2^22: fits 25 bits)
        wire [7:0] c8 = s24_ride[8 * (2 - ch) +: 8];
        reg [32:0] t;                        //TIMES: the corner's colour x the total
        //2026-11-17: As DSP blocks Gowin's netlist gave wrong colours (zero or too dark; the plain Verilog was right): the
        //known DSP trap again. 2026-11-18: tested one at a time with part_netlist_check.py equal lighting: sun_c_now (9 x 15)
        //as a DSP block is the faulty one (306,270 of 637,559 clocks different); t_now (8 x 25) as a DSP block is fine (0 clocks
        //different), so only sun_c_now stays in logic. Cells saved against both in logic: 600 LUT, 717 ALU (DSP cells 23 -> 26).
        wire [23:0] sun_c_now /* synthesis syn_dspstyle = "logic" */;
        assign sun_c_now = sun_amt * facing_late;
        wire [32:0] t_now;
        assign t_now = c8 * total;
        //----- SHINE (2026-11-18): this channel of the highlight -----
        //moves 24, 25: the sun's highlight x its colour. The sun's colour amount one move late (sun_amt_late) is
        //              sun 0's on move 24 and sun 1's on move 25.
        //moves 25, 26: the lamp's faded highlight x its colour (lamp_amt: lamp 0's on move 25, lamp 1's on move 26)
        reg [8:0] sun_amt_late;
        reg [8:0] lamp_amt;
        wire [17:0] shine_sun_now, shine_lamp_now;
        assign shine_sun_now = sun_amt_late * sun_high;
        assign shine_lamp_now = lamp_amt * lamp_faded;
        //Each product (0 .. 65,536; 256 = 1 level of colour) keeps its top 12 bits (1/8 of a level: the model's
        //change 5; 5 bits fewer in every register and adder from here on)
        reg [11:0] shine_sun, shine_lamp;    //each at most 2,048
        //moves 26, 27: SUM, as plain adders in a row (no running sum that feeds itself: that shape, after a
        //multiply, is what Gowin built wrong as a DSP block for sun_c_now above; it would save 26 flip-flops a
        //channel and cost as many logic cells for its picks):
        //   shine_sun_before = the sun product of the move before (sun 0's, on move 26)
        //   move 26: shine_sum_3 = sun 0 + sun 1 + lamp 0          move 27: shine_sum = that + lamp 1
        reg [11:0] shine_sun_before;
        reg [13:0] shine_sum_3;              //(at most 4 x 2,048: 14 bits)
        reg [13:0] shine_sum;
        //move 28: STRENGTH: the sum x the kind's strength (14 x 9 bits; a plain product with a register after it)
        wire [22:0] shine_times_now;
        assign shine_times_now = shine_sum * strength_amt;
        reg [22:0] shine_times;              //2^11 = 1 level of colour; 0 for a corner with no shine (see below)
        //(for move 29) + a half, / 2^11, at most 255: what OUT adds
        wire [13:0] shine_rounded = {1'b0, shine_times[22:10]} + 14'd1;      //(bit 0 is dropped below: + a half)
        wire [7:0] shine_add = (shine_rounded[13:1] > 13'd255) ? 8'd255 : shine_rounded[8:1];
        always @(posedge clk) begin
            if (adv_g[2]) begin
                sun_amt <= amount_of(at_g2[0] ? sun_colours[8 * (2 - ch) +: 8] : sun_colours[24 + 8 * (2 - ch) +: 8]);
                sun_c <= sun_c_now;
                suns <= (at_g2[2] ? {2'd0, ambient_amt, 14'd0} : suns) + {1'd0, sun_c};
                if (at_g2[1] || at_g2[2])
                    total <= (at_g2[1] ? suns : total) + {2'd0, lamp_now};
                t <= t_now;
                sun_amt_late <= sun_amt;
                lamp_amt <= amount_of(at_g2[2] ? lamp_colours[8 * (2 - ch) +: 8] : lamp_colours[24 + 8 * (2 - ch) +: 8]);
                shine_sun <= shine_sun_now[16:5];
                shine_lamp <= shine_lamp_now[16:5];
                shine_sun_before <= shine_sun;
                shine_sum_3 <= {2'd0, shine_sun_before} + {2'd0, shine_sun} + {2'd0, shine_lamp};
                shine_sum <= shine_sum_3 + {2'd0, shine_lamp};
                //(kind 0 or unlit: exactly 0, whatever the path worked out. Its strength is 0 then, so the product
                //is 0 on the chip anyway; cleared here as well so that a light setting that was never written
                //cannot leave an unknown value in a simulation. The register's own clear input: no logic.)
                if (shine_on_28) shine_times <= shine_times_now;
                else shine_times <= 23'd0;
            end
        end
    end
endgenerate

//===== Move 26: ROUND: the lit colour (alpha kept), or the colour as it was. It stays 3 moves. =====
reg [31:0] lit_colour;
always @(posedge clk) begin
    if (advance_b && at_b[1])
        lit_colour <= s25_ride[32] ? {s25_ride[31:24], round_channel(colour[0].t), round_channel(colour[1].t),
                                      round_channel(colour[2].t)}
                                   : s25_ride[31:0];
end

//==================================================================================================================
//  REFLECTIONS (2026-11-20): the corner's u, v in the surroundings picture (reflect_uv.v; see REFLECTIONS above)
//==================================================================================================================
//(N goes in on move 8: h0, h1, h2 all hold this corner's parts then; V and nv are this unit's shine registers)
reflect_uv reflect (
    .clk(clk), .advance(adv_g[3]),
    .normal_x(h0), .normal_y(h1), .normal_z(h2), .nv(nv), .view_x(v_x), .view_y(v_y), .view_z(v_z),
    .tag(reflect_tag), .frame(reflect_frame), .log2s(reflect_log2s), .u(reflect_u), .v(reflect_v)
);

//===== Move 29: OUT: the lit colour + the highlight (rounded), each of red, green, blue at most 255 (2026-11-18) =====
//For kind 0 and for an unlit corner what is added is exactly 0 (STRENGTH's register is cleared for it): the colour
//goes through as it is.
function [7:0] add_held(input [7:0] c, input [7:0] more);
    reg [8:0] sum;
    begin
        sum = {1'b0, c} + {1'b0, more};
        add_held = sum[8] ? 8'd255 : sum[7:0];
    end
endfunction
always @(posedge clk) begin
    if (advance_b)
        colour_out <= {lit_colour[31:24], add_held(lit_colour[23:16], colour[0].shine_add),
                       add_held(lit_colour[15:8], colour[1].shine_add), add_held(lit_colour[7:0], colour[2].shine_add)};
end

endmodule
