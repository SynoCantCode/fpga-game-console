// projection.v
// The front half's first step after the command list: turns a shape's 3D corners into screen corners for setup.
// A shape is stored once, in its own coordinates (a cube centred on 0, ...). For each corner:
//   1. MOVE IT: one matrix x the corner puts it where it is in the world, turned, and as the camera sees it
//          X = m00.x + m01.y + m02.z + m03        (X = right, Y = up, Z = distance in front of the camera)
//          Y = m10.x + m11.y + m12.z + m13
//          Z = m20.x + m21.y + m22.z + m23        (12 multiplies: the DSP blocks; one corner per clock)
//   2. TOO CLOSE? closer than the near limit (or behind the camera): the triangle is CUT along the near limit
//      (clipping, 2026-11-18: see "CLIPPING" below; before, it was dropped whole)
//   3. PERSPECTIVE: divide by the distance, so far things come out smaller:
//          screen x = 640 + X x focal / Z,   screen y = 360 - Y x focal / Z    (in 1/16 pixel for setup)
//          its depth for setup = near / Z, scaled so the near limit = 2^32 (bigger = closer)
//      1 / Z comes from the reciprocal unit (a table + Newton's method, 11 stations); the rest is multiplies.
// Then a collector puts the 3 corners back together into a triangle for setup.
// LIGHTING (2026-11-13): alongside stations 1 - 23 (1 - 12 before the lamps, 2026-11-15), the light unit (lighting.v) works out each corner's lit colour
// from its normal (for a LIT triangle; otherwise the colour stays as it is); from station 13 on, the lit colour rides
// along instead. The SUN LIGHTS settings change only when no corner is in stations 1 - 12; the normal scale (part of
// the MATRIX) rides along with its corner inside the light unit.
// A triangle whose corner lands so far off the screen that it doesn't fit in setup's numbers (about 2,000 pixels
// out) is cut as well, along four side limits a little inside that range.
//
// CLIPPING (2026-11-18; the cutting itself is clipper.v, the model test/clip/clip_model.py):
//   THE COMMON CASE COSTS NOTHING. Beside the stations, each corner gets three flags: closer than near, too far away
//   for the numbers (2^36), outside a side limit (|X| or |Y| more than side_k x Z). A triangle with no flag goes
//   through exactly as before: the same clocks, the same numbers.
//   A TRIANGLE WITH A FLAG IS DIVERTED at the collector (move 35 since 2026-11-20; 29 before), where its three LIT colours are: its corners'
//   camera-space X, Y, Z (carried to there in LUT-memory lines beside the stations), colours and u, v go into the
//   clipper, which cuts it (0 to a few triangles, still in camera space).
//   THE PIECES RE-ENTER THIS LINE AT THE FRONT, one corner every third move like any corner: X, Y, Z go straight into
//   station 2's sum (the matrix is skipped: HOLD is empty, so its three products are 0, and the piece's number
//   takes the place of the row's "move" entry); the colour goes in as "not lit", so the light unit hands it back
//   as it is. So the divide by distance is this line's own: no second one is built.
//   THE ORDER OF THE TRIANGLES STAYS. When a triangle is diverted, up to 3 later triangles are already in the line
//   behind it. They would come out before the pieces. So from that moment ("diverting") no new triangle is taken
//   (tri_ready low), and every triangle that reaches the collector goes into the clipper's queue too, behind the
//   cut one, and comes round again in its turn (cut if it needs it, else as it is: the same numbers go through the
//   same stations twice, so its screen numbers are the same). When the clipper is empty and the last of those
//   triangles has been collected, the line takes new triangles again, behind the pieces still in it.
//   A corner that comes back carries a mark ("re"): it is never diverted again.
//   THE TEXTURE'S NUMBERS: a piece gets its own entry in the texture queue when its last corner goes in (the
//   triangle's "textured" and slot, the piece's own cut u, v), so the queue's order is the line's order, as before.
//   COUNTS: dropped_near = triangles with a corner closer than near (cut, or gone if all three are);
//   dropped_too_far_out = triangles cut at a side limit only; clip_lost = triangles really lost (a corner beyond
//   2^36, a triangle or piece that still does not fit setup's numbers, the clipper's shape too big: none expected).
//
// SHINE (2026-11-18): the light unit also adds a HIGHLIGHT to each lit corner's colour (lighting.v, SHINE). For that
// its answer is ready 3 moves later (move 29, was 26), so THIS LINE IS 29 STATIONS LONG (was 26): every number that
// waits for the collector waits 3 moves more (the tags and switches, the depth, the screen x and y, clipping's
// camera-space X, Y, Z and its side flag). 3 more, not fewer: the phase (0, 1, 2) of every station past 26 stays
// what it was, and the depth of the line stays one of the good ones for the memory traffic (see LAST below: 20 and
// 26 were the fast depths, 24 and 27 the slow ones: the fast ones are 3 apart).
// The triangle's shine KIND (0 = none, 1 - 3; from the SHINE command) comes in with the triangle and goes to the
// light unit with each corner. A corner that comes back from the clipper is "not lit", so it gets no second
// highlight: its colour already has the highlight its triangle's corners were given the first time through.
//
// REFLECTIONS (2026-11-20; docs/GPU_transparency_reflections_plan.md; the math: test/reflect/reflect_model.py): a LIT
// triangle with a REFLECT kind (1 - 3, from the REFLECT command) shows the SURROUNDINGS PICTURE instead of a texture
// of its own: when it is taken, it is made TEXTURED with the kind's slot (from the REFLECT SETUP command: one slot
// for each kind; the slot's description says how strongly the picture is added: texture_slots.v), and its own UV
// record (if any) is not used: each corner's u, v come from the light unit (reflect_uv.v: the dual-paraboloid map
// since 2026-11-21, with the program's FRAME), ready on move 35. So THIS LINE IS 35 STATIONS LONG (29 before): the light unit's lit colour
// waits 6 moves more (a LUT-memory line), and so do the numbers that wait for the collector. At the collector a
// reflective triangle's corners give their u, v to the clipper (a cut piece's u, v are cut from them, as a
// texture's) and to setup, in place of the queue's. (35, not 38: with 38 the clipper's queue of 16 corners could
// overflow; at 35 the most it can be given is 5 triangles, as before.)
// (2026-11-21) THE DUAL PICTURE: two halves side by side, the TRIANGLE choosing one for all its corners. The light unit
// makes that choice itself (reflect_uv.v: corner 2's numbers are 3 and 6 moves behind corners 1 and 0, and it hands
// each corner the u, v in its triangle's half on move 35), so each corner's u, v are already the triangle's when they
// reach the collector: the clipper and setup take them as they come, as before. All it needs from here is the tag of
// the corner on station 34 (tag_before_last). (The picture is two halves wide: u is 19 bits, v 18.)
// The settings of REFLECT SETUP (the frame, the picture's size, the 3 slots) are taken, as SUN LIGHTS, only when no
// corner is in the line.
//
// THE TIMETABLE (2026-11-17, the chip was too full: hardware shared between moves). The line still moves one station
// per "advance" and a corner spends 29 moves in it (26 before shine, 2026-11-18), but a corner now enters at most every THIRD move ("phase":
// 0, 1, 2, 0, ...; a corner enters on a phase-0 move), so two empty places follow every corner and the work is spread
// over them: the matrix goes through 3 multipliers one ROW a move (X, then Y, then Z), and X and Y go through ONE
// perspective path one after the other. Counting moves from the one that puts the corner in (move 1), what is LOADED:
//   1, 2, 3   PRODUCTS  row 0, 1, 2 of the matrix x the corner       2, 3, 4   SUM   X, then Y, then Z (s2)
//   5         NEAR      too close?; Z into the reciprocal (it stays there 3 moves, so 1/Z stays 3 moves as well)
//   6 - 16    the reciprocal works (11 stations); X and Y wait in a line 15 moves long
//   17        SCALE     (1/Z) x focal, and near x (1/Z)               18, 19   TIMES   X, then Y x that; 18: the depth
//   19, 20    ROUND     + a half (so the shift rounds)               20, 21   SHIFT   back to 1/16 pixel
//   21, 22    SCREEN    + the middle of the screen (x), the middle - (y); still fits?
//   then the screen x, y and the depth wait for move LAST (35 since 2026-11-20, 29 before), where the collector takes the corner.
// A triangle (3 corners) takes 9 moves to go in; they arrive from DDR3 about 40 clocks apart on average.
// (Before 2026-11-17: one corner a move, 9 + 12 multipliers at once; then every second move.)
//
// Numbers: positions and matrix entries are fixed point with 16 bits after the point ("Q16.16": 1.0 = 65,536).
// The 9 turn-and-size entries are multiplied using only their bottom 27 bits (Q11.16), so each multiply fits ONE DSP
// block (27 x 32 bits) instead of two: they must stay between -1,024 and +1,024 (a turn is at most 1; sizes up to
// 1,024 times). The 3 move entries (column 3) are added, not multiplied: full 32 bits. Likewise the near limit is
// multiplied using its bottom 27 bits: it must be under 2,048 units.
// The matrix is set with matrix_valid / matrix_ready; it applies to every triangle taken after it.

module projection (
    input wire clk,
    input wire reset,

    //===== Settings =====
    input wire [15:0] focal,                 //the zoom: pixels per unit at distance 1 (e.g. 738 for a 52-degree view)
    input wire [31:0] near,                  //the near limit, Q16.16 (under 2,048: see above)
    input wire [20:0] side_k,                //(clipping, 2026-11-18) the side limits: |X| / Z and |Y| / Z at the most,
                                             //Q16.16 = (21,760 - 64) x 4,096 / focal, held under 2^21 (clip_model.py
                                             //side_limit_k; gpu.v works it out from the zoom, which is fixed there)

    //===== The matrix: 12 entries, Q16.16, entry (row i, column j) at bits (i x 4 + j) x 32 =====
    input wire matrix_valid,
    output wire matrix_ready,
    input wire [415:0] matrix,                   //(+ the normal scale, Q16.16, at bits 384 - 415)

    //===== Triangles in: 3 corners, each x, y, z (Q16.16), corner k at bits k x 96 =====
    input wire tri_valid,
    output wire tri_ready,
    input wire [287:0] corners,
    input wire [95:0] colour_in,                       //the 3 corners' colours, corner k at bits 32 x k
    input wire [3:0] switches_in,
    input wire [1:0] blend_in,                         //(transparency, 2026-11-19) its blend mode (it rides to setup
                                                       //  untouched, with the texture's numbers)
    input wire [89:0] normals_in,                      //the 3 corners' normals, corner k at bits 30 x k
    input wire lit_in,                                 //1 = light this triangle
    input wire [1:0] shine_in,                         //(shine, 2026-11-18) its shine kind: 0 = none, 1 - 3
    input wire fogged_in,                              //1 = fog it (it just rides along to setup)
    input wire textured_in,                            //(textures, 2026-11-15) 1 = textured: its slot and its u, v
    input wire [7:0] texture_slot_in,                  //  (they go to setup untouched: see "The texture's numbers")
    input wire [191:0] uvs_in,                         //corner k's u at bits 64 x k, v at 64 x k + 32 (1/256 texel)
    input wire [1:0] reflect_in,                       //(reflections, 2026-11-20) its REFLECT kind: 0 = none, 1 - 3
    //===== REFLECT SETUP (2026-11-20; command_processor.v's layout): taken when no corner is in the line =====
    //bits 0 - 143 the FRAME (3 x 3, Q1.14, row i column j at bits 16 x (3 i + j)), 144 - 151 / 152 - 159 / 160 - 167
    //the texture slot of reflect kind 1 / 2 / 3, 168 - 171 log2 of the picture's width (= height) in texels
    input wire reflect_valid,
    output wire reflect_ready,
    input wire [171:0] reflect_setup,
    //===== The SUN LIGHTS (command_processor.v's layout): ambient, the 4 suns' directions, their colours =====
    input wire lights_valid,
    output wire lights_ready,
    input wire [311:0] lights,
    //===== The LAMPS (command_processor.v's layout, 2026-11-15): lamp k at bit 128 x k: x, y, z, colour, range =====
    input wire lamps_valid,
    output wire lamps_ready,
    input wire [255:0] lamps,
    //===== The lamps' fade tables (from the LAMP_TABLE register; written only while no lit triangle is drawn) =====
    input wire [1:0] lamp_table_write,
    input wire [7:0] lamp_table_row,
    input wire [15:0] lamp_table_word,
    //===== Shine's tables and strengths (from the SHINE_TABLE register, 2026-11-18; lighting.v says what the bits are) =====
    input wire [1:0] shine_table_write,
    input wire [10:0] shine_table_row,
    input wire [15:0] shine_table_word,

    //===== To setup =====
    output reg out_valid,
    input wire out_ready,
    output reg signed [15:0] x0, y0, x1, y1, x2, y2,      //1/16 pixel
    output reg [31:0] z0, z1, z2,                         //near / distance (bigger = closer)
    output reg [95:0] colour,                          //the 3 corners' colours (corner k at bits 32 x k)
    output reg [3:0] switches,
    output reg [1:0] blend,                            //(transparency, 2026-11-19: as it came in)
    output reg fogged,
    output reg textured,                               //(textures, 2026-11-15: as they came in)
    output reg [7:0] texture_slot,
    output reg [191:0] uvs,

    output wire busy,
    output reg [31:0] dropped_near,           //triangles with a corner too close: cut at the near limit (2026-11-18:
                                              //  before, dropped), or gone when all three corners are
    output reg [31:0] dropped_too_far_out,    //  ... cut at a side limit only (before: dropped)
    output reg [31:0] clip_lost               //triangles really lost (see CLIPPING in the header): none expected
);

localparam LAST = 35;                    //(2026-11-20: 35, the corner's u, v for a reflection are ready on move 35) the last station (29 since 2026-11-18: the light unit with shine answers on move
                                         //29; 3 more than 26 keeps every phase and the kind of depth measured below)
                                         //(26 before: 20 - 26: waits after SCREEN, 2026-11-15: the light unit with the
                                         //lamps (math v3) is 23 stations, and its lit colour must ride one more. 26, not
                                         //the 24 that would do: the depth changes how setup's memory writes meet the other
                                         //traffic. Measured, 32,768 triangles, speed model: depth 19 17.52 ms, 20 17.44,
                                         //24 17.86 (2% slower: on the board 56.0 fps vs 57.2), 25 17.53, 26 17.44, 27 17.84)
localparam RECIP_OUT = 14;               //the station where the reciprocal's answer is ready (3 + its 11)

//===== The matrix =====
reg signed [31:0] m [0:11];
//a turn-and-size entry as the multiplier uses it: its bottom 27 bits, with their sign (Q11.16, -1,024 .. +1,024)
function signed [26:0] turn(input [31:0] entry);
    turn = entry[26:0];
endfunction
integer i;

//===== Station HOLD: the triangle being fed in, one corner every third move =====
reg hold_full;
reg [287:0] hold_corners;
reg [95:0] hold_colour;                  //(each corner's colour slides down with its corner)
reg [89:0] hold_normals;                 //  (and its normal)
reg hold_lit;
reg [1:0] hold_shine;                    //(shine, 2026-11-18) the triangle's shine kind
reg [3:0] hold_switches;
reg hold_fogged;
reg [1:0] feed;                          //which corner goes in next (0, 1, 2)

//===== The texture's numbers wait beside the line, one entry per triangle (2026-11-15) =====
//A triangle's "textured", slot and u, v aren't changed by anything here, so they don't walk through the 26 stations
//with each corner (64 bits x 26 registers a corner). They wait in a small queue: in when the triangle is taken, out
//when its LAST corner reaches the collector, kept or dropped (every triangle leaves the line exactly once, in order).
//16 places: more than the line can hold (29 stations = 10 triangles, + the one in HOLD; 26 = 9 before shine).
reg [203:0] texture_ride [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;   //(LUT memories, 2026-11-17: 16 places took 8 block RAM sites, 1/32 used)         //{reflective (2026-11-20), blend mode (2026-11-19), textured, slot, u and v}
reg [3:0] ride_in, ride_out;
wire [203:0] ride_now = texture_ride[ride_out];      //the triangle whose last corner is at the collector
//(2026-11-20: 35 stations = 12 corners = 4 triangles, + the one in HOLD: 16 places are still more than enough)
//the corner going in is always at the bottom: after each one, the corners slide down by one (no selector needed)
wire signed [31:0] vx = hold_corners[31:0];
wire signed [31:0] vy = hold_corners[63:32];
wire signed [31:0] vz = hold_corners[95:64];

//===== The line moves together; it stops only when a finished triangle can't be handed to setup yet =====
reg [LAST:0] full;                       //full[k] = station k holds a corner (bit 0 unused)
//(2026-11-17, the chip was too full) What RIDES ALONG with a corner, untouched: which corner of its triangle it is
//(the tag), the switches, and from station LIGHT_OUT + 1 on its lit colour. They were registers at every station
//(tag [1:26], ride_switches [1:26], ride_colour [1:26]); now they wait in delay_lut lines (LUT memories: what goes
//in on a move comes out DELAY moves later, exactly as DELAY registers in a row), cut where a value is read:
//   tag + switches: 25 moves (a line of 16 + a line of 9) -> tag_before_last (read for the copies of "advance")
//                   -> one register each: tag_last, switches_last (the last station: "advance" and the collector read them)
//   the colour:     the corner's own colour is not carried at all: the light unit carries it (and gives it back
//                   unchanged for an unlit corner). Its answer, lit_colour, is ready on move 29; 6 moves later (LAST = 35): colour_last
wire [7:0] ride_16, ride_25;             //{re, fogged, switches, tag} after 16 and after LAST - 1 moves (re: clipping,
                                         //2026-11-18: 1 = this corner came back from the clipper)
wire [1:0] tag_before_last = ride_25[1:0];   //station 25's tag
reg [1:0] tag_last;                      //the last station's: which corner of its triangle it is
reg [4:0] switches_last;                 //the last station's switches (bit 4 = fogged)
reg re_last;                             //the last station's corner came back from the clipper
wire [31:0] colour_last;                 //the last station's colour (a register: a LUT-memory line's answer)
wire advance = !(full[LAST] && tag_last == 2'd2 && out_valid);

//===== COPIES OF "advance" (2026-11-13): one per group of stations =====
//"advance" moves every station's registers: ~3,400 loads on one wire (the 2026-11-12 builds: 5 ns of wire, failing
//in one layout). Each group below gets its OWN copy, worked out from its OWN copies of the three registers "advance"
//comes from (full[LAST], "tag_last is corner 2", out_valid), so each copy's wire only reaches its group. The copies
//take exactly the same values as the originals every tick (the tests check: projection_colours_tb, gpu_tb).
//syn_preserve: without it the tool merges identical registers back into one (seen 2026-11-11).
//  copy 0: the tags, colours, switches riding along   copy 1: stations 1 - 3     copy 2: stations 4 - 14 (waiting)
//                                                     (copy 2 also: clipping's side lines and side test, 2026-11-18)
//  copy 3: stations 15 - 29                           copy 4: the reciprocal     copy 5: HOLD, "full", the collector
//  copies 6, 7 (2026-11-13, lighting): the light unit's stations 1 - 6 and 7 - 23 + the 2 lamps (2026-11-15)
localparam COPIES = 8;
(* syn_preserve = 1 *) reg [COPIES-1:0] last_full_c;     //copies of full[LAST]
(* syn_preserve = 1 *) reg [COPIES-1:0] last_corner2_c;  //copies of (tag_last == 2)
(* syn_preserve = 1 *) reg [COPIES-1:0] out_valid_c;     //copies of out_valid
wire [COPIES-1:0] advance_c = ~(last_full_c & last_corner2_c & out_valid_c);
//(2026-11-18) 3 MORE COPIES, for the light unit alone (advance_l): with shine its copy 7 had 1,431 loads (build
//SH_r2rep), the widest signal in the design. Kept apart from advance_c (the benches compare advance_c, 8 wide, with
//advance on every clock); loaded by the same lines from the same values, below.
//(2026-11-20) a 4th: the light unit's reflections (reflect_uv.v)
(* syn_preserve = 1 *) reg [3:0] last_full_l;
(* syn_preserve = 1 *) reg [3:0] last_corner2_l;
(* syn_preserve = 1 *) reg [3:0] out_valid_l;
wire [3:0] advance_l = ~(last_full_l & last_corner2_l & out_valid_l);

//===== The light unit, alongside stations 1 - 23 (with the 2 lamps) =====
localparam LIGHT_OUT = 29;               //the station where the light unit's lit colour is ready; it then waits for LAST
                                         //(2026-11-20) in a LUT-memory line (29 since 2026-11-18: shine's highlight
                                         //is added; 26 since 2026-11-17: the unit shares its hardware over the moves; was
                                         //24 with the 2 lamps, 12 before them)
reg [31:0] normal_scale;                 //from the MATRIX
reg [23:0] ambient;                      //from SUN LIGHTS
reg [191:0] sun_directions;
reg [95:0] sun_colours;
wire [31:0] lit_colour;
wire [18:0] reflect_u;                   //(2026-11-20) the corner's u, v in the surroundings picture (move 35 = LAST;
wire [17:0] reflect_v;                   //  u 19 bits since 2026-11-21: the dual picture is two halves wide)
//REFLECT SETUP's settings (2026-11-20)
reg [143:0] reflect_frame = 144'd0;
reg [3:0] reflect_log2s = 4'd8;
reg [7:0] reflect_slot_1 = 8'd0, reflect_slot_2 = 8'd0, reflect_slot_3 = 8'd0;
//THE PHASE (2026-11-17): 0, 1, 2, 0, ... one step a move. A corner goes in on a phase-0 move; that move multiplies
//row 0 of the matrix, the next two moves rows 1 and 2 (the corner stays at the bottom of HOLD for the three).
//(the simulation-only CORNER_RATE_DIV switch of 2026-11-15 is gone: this is that idea, built)
reg [1:0] phase = 2'd0;
always @(posedge clk) if (advance_c[5]) phase <= (phase == 2'd2) ? 2'd0 : phase + 2'd1;
//this move's row of the matrix: its 3 turn-and-size entries and its move entry
wire signed [31:0] row_0 = (phase == 2'd0) ? m[0] : (phase == 2'd1) ? m[4] : m[8];
wire signed [31:0] row_1 = (phase == 2'd0) ? m[1] : (phase == 2'd1) ? m[5] : m[9];
wire signed [31:0] row_2 = (phase == 2'd0) ? m[2] : (phase == 2'd1) ? m[6] : m[10];
wire signed [31:0] row_move = (phase == 2'd0) ? m[3] : (phase == 2'd1) ? m[7] : m[11];
wire feeding;                            //a corner goes into station 1 on this move (worked out below; declared here
                                         //because the light unit's instance uses it: 2026-11-17, build MK: used before
                                         //its declaration, Gowin took it for an unconnected wire and removed the
                                         //whole front half; the simulator had not minded)
reg signed [39:0] s2;                    //(station 2's sum: X, then Y, then Z; declared here, before the light unit uses it)
//===== CLIPPING (2026-11-18): the corners that come back from the clipper, one at a time =====
//A corner goes in on a phase-0 move like any corner, when HOLD is empty. On that move and the next two its X, then
//Y, then Z take the place of the matrix row's "move" entry (re_part); HOLD's corner is 0 by then (it has slid out),
//so the three products are 0 and station 2's sum is the number itself. Its colour goes to the light unit as "not
//lit". The clipper keeps the corner showing until "oc_take" (the move its Z goes in).
wire oc_valid;
wire [1:0] oc_tag;                       //which corner of its triangle
wire signed [39:0] oc_x, oc_y, oc_z;     //camera space, Q16.16
wire [31:0] oc_colour, oc_u, oc_v;
wire [15:0] oc_meta;                     //{blend mode, textured, slot, fogged, switches}
reg re_active;                           //a returning corner is going in (set on its first move, till its third)
reg diverting;                           //triangles at the collector go to the clipper; no new triangle is taken
wire re_start = oc_valid && !re_active && !hold_full && phase == 2'd0;
wire re_feed = re_start && advance_c[5];
wire re_sel = re_start || re_active;     //this move's numbers come from the clipper
wire signed [39:0] re_part = (phase == 2'd0) ? oc_x : (phase == 2'd1) ? oc_y : oc_z;
wire oc_take = re_active && advance_c[5] && phase == 2'd2;
reg [127:0] re_uv;                       //the piece's corners 0 and 1: their u, v wait for corner 2
//THE LAMPS' settings (2026-11-15): from the LAMPS command, taken (as SUN LIGHTS) only when no corner is in the light
//unit's stations; off (colour 0) until the first LAMPS
reg [191:0] lamp_positions = 192'd0;
reg [47:0] lamp_colours = 48'd0;
reg [7:0] lamp_ranges = 8'd0;
assign lamps_ready = !hold_full && (full[LAST:1] == 0) && !diverting;
//the corner's camera-space position for the lamps: station 2's sum (X, then Y, then Z, one a move),
//held to 32 bits (Q16.16; a far one saturates, which gives the lamps the same answer: their distance is held to
//+-2,048 units anyway)
function signed [31:0] hold32(input signed [39:0] v);
    hold32 = (v > 40'sd2147483647) ? 32'sh7FFFFFFF : (v < -40'sd2147483648) ? 32'sh80000000 : v[31:0];
endfunction
assign lights_ready = !hold_full && (full[LAST:1] == 0) && !diverting;   //no corner in the light unit's stations
assign reflect_ready = !hold_full && (full[LAST:1] == 0) && !diverting;  //(2026-11-20) the same
lighting #(.MORE(1)) light (
    .clk(clk), .advance_a(advance_c[6]), .advance_b(advance_c[7]), .advance_more(advance_l), .phase_in(phase),
    .normal_in(hold_normals[29:0]), .colour_in(re_sel ? oc_colour : hold_colour[31:0]),
    .lit_in(hold_lit && !re_sel), .normal_scale_in(normal_scale),      //(a returning corner: its colour, not lit)
    .shine_in(hold_shine),                                             //(the light unit ignores it for an unlit corner)
    .shine_table_write(shine_table_write), .shine_table_row(shine_table_row), .shine_table_word(shine_table_word),
    .turn_row({turn(row_2), turn(row_1), turn(row_0)}),
    .ambient(ambient), .sun_directions(sun_directions), .sun_colours(sun_colours),
    .position_part(hold32(s2)),
    .lamp_positions(lamp_positions), .lamp_colours(lamp_colours), .lamp_ranges(lamp_ranges),
    .lamp_table_write(lamp_table_write), .lamp_table_row(lamp_table_row), .lamp_table_word(lamp_table_word),
    .reflect_frame(reflect_frame), .reflect_log2s(reflect_log2s), .reflect_tag(tag_before_last),
    .colour_out(lit_colour), .reflect_u(reflect_u), .reflect_v(reflect_v)
);

//(the phase and the row of the matrix for this move are declared above the light unit, which uses them)
//A new triangle is taken on a phase-2 move only, so its first corner goes in on the very next move (phase 0), and
//"HOLD is full on a phase-2 move" always means: the corner at the bottom went in two moves ago and its third row is
//being multiplied on this move; the next corner then slides down.
//(clipping, 2026-11-18: none while "diverting": the pieces and the triangles behind them come first)
assign tri_ready = advance_c[5] && phase == 2'd2 && (!hold_full || feed == 2'd2) && !diverting;
wire take_triangle = tri_valid && tri_ready;
//(2026-11-20) REFLECTIONS: the triangle being taken is reflective (lit, and a reflect kind), and its kind's slot
wire reflect_on = lit_in && (reflect_in != 2'd0);
wire [7:0] reflect_slot = (reflect_in == 2'd1) ? reflect_slot_1 : (reflect_in == 2'd2) ? reflect_slot_2 : reflect_slot_3;
//no new matrix while a triangle is being fed, nor while a corner is in stations 1 - 4: its normal scale is still
//being read there (the light unit's moves 3 - 5)
assign matrix_ready = !hold_full && (full[4:1] == 0) && !diverting;
assign feeding = (hold_full && advance_c[5] && phase == 2'd0) || re_feed;      //(or a corner back from the clipper)
wire corner_done = hold_full && advance_c[5] && phase == 2'd2;       //the bottom corner's last row goes in

//===== Station 1: PRODUCTS (this move's row: 3 multiplies), and the row's move entry =====
reg signed [58:0] pr_0, pr_1, pr_2;      //the row's entry 0 / 1 / 2 x the corner's x / y / z
reg signed [39:0] move_part;             //(40 bits since 2026-11-18: a returning corner's X, Y, Z go in here)

//===== Station 2: SUM (X after the corner's move 2, Y after 3, Z after 4) =====
//(the three products of a row) / 2^16 + the row's move: 40 bits is plenty (distances up to half a million units)
function signed [39:0] row_sum(input signed [58:0] a, input signed [58:0] b, input signed [58:0] c,
                               input signed [39:0] t);
    reg signed [60:0] sum;
    begin
        sum = a + b + c;
        row_sum = (sum >>> 16) + t;
    end
endfunction

//===== Move 5: NEAR (too close?) and into the reciprocal =====
//(loaded on the corner's move 5 only, when s2 holds its Z: phase 1. It then stays 3 moves, so the reciprocal's answer
//stays 3 moves too: long enough for X and then Y to be multiplied by it.)
reg [35:0] s3_distance;
//TIMING (2026-12-03, harden 3): a copy of the near limit kept HERE, a tick behind gpu_registers' near. That register
//sits in the register block, about 50 rows away (a 4.9 ns wire in IOB_r0, the only start of the registers -> project
//failures). near only changes at the front half's frame start (front_begin) and the frame's first corner arrives
//many ticks later (the command list is fetched from DDR3 first), so a tick's delay never shows.
reg [31:0] near_here;
always @(posedge clk) near_here <= near;

wire s2_bad = (s2 < $signed({8'd0, near_here})) || (s2 >= 40'sd68719476736);     //closer than near, or beyond 2^36

//===== Moves 6 - 16: the reciprocal works (1 / distance); X, Y and "bad" wait alongside =====
wire [35:0] recip_r;
wire [5:0] recip_p;
reciprocal recip (.clk(clk), .advance(advance_c[4]), .area(s3_distance), .r(recip_r), .p(recip_p));
//X and Y wait in ONE delay_lut line, one behind the other (15 moves: X comes out for move 18, Y for move 19);
//"bad" (it stays 3 moves, as the distance) in a line of 14 moves: it comes out for moves 20 - 22
wire signed [39:0] xy_wait;              //X, then Y
reg w_bad3;                              //move 5's "bad"
reg w_far3;                              //(clipping) move 5's "beyond 2^36": such a triangle is still dropped whole
wire bad_wait, far_wait;
delay_lut #(.WIDTH(40), .DELAY(15), .START(0)) wait_xy (.clk(clk), .advance(advance_c[2]), .in(s2), .out(xy_wait));
delay_lut #(.WIDTH(2), .DELAY(14), .START(1)) wait_bad (.clk(clk), .advance(advance_c[2]), .in({w_far3, w_bad3}),
                                             .out({far_wait, bad_wait}));
//===== CLIPPING (2026-11-18): the corner's X, Y, Z ride on to the collector; "outside a side limit?" on the way =====
//xy_wait gives X, Y, Z one behind the other (for moves 18, 19, 20). Two more lines: 4 moves (X, Y, Z for moves 22,
//23, 24) and LAST - 23 moves (for moves LAST - 1, LAST, LAST + 1: 34, 35, 36 since 2026-11-20; 28, 29, 30 with shine; 25, 26, 27 before). On move LAST + 1 the
//collector takes the corner: the line shows its Z then, and two registers hold the Y and the X that came just before.
//THE SIDE TEST (clip_model.plane_distances): kz = (side_k x Z) >> 16; outside when kz + X, kz - X, kz + Y or kz - Y
//is below 0.
//   move 20 (xy_wait shows Z)   side_product <= side_k x Z's bottom 35 bits (ONE DSP block: 21 x 35, both never
//                               negative. All 36 bits of Z would not fit its 36-bit SIGNED side: Gowin then builds
//                               two blocks and adds them, the kind of split it has got wrong before); Z's bit 35 waits
//   move 21                     side_kz <= (the product + side_k x 2^35 if Z's bit 35 is set) >> 16
//   move 22 (xy_19 shows X)     side_x <= X is outside         (two adders, used for X and then for Y)
//   move 23 (xy_19 shows Y)     side_flag <= X or Y is outside
//   move 26                     side_late <= side_flag
//   move 29                     side_later <= side_late (2026-11-20, for the reflections: the line is 35 long)
//   move 32                     side_latest <= side_later
//   move 35                     side_last <= side_latest: the collector reads it on move 36
//(All of this moves on copy 2 of "advance", the waits' copy: it had the fewest loads.)
wire signed [39:0] xy_19, xy_22;
delay_lut #(.WIDTH(40), .DELAY(4), .START(2)) wait_xy_19 (.clk(clk), .advance(advance_c[2]), .in(xy_wait), .out(xy_19));
delay_lut #(.WIDTH(40), .DELAY(LAST - 23), .START(3)) wait_xy_22 (.clk(clk), .advance(advance_c[2]), .in(xy_19), .out(xy_22));
reg signed [39:0] c26_y, c26_x;          //the corner at the collector: its Y and X (its Z is xy_22)
reg [55:0] side_product;                 //side_k x Z's bottom 35 bits
reg side_top;                            //Z's bit 35
wire [56:0] side_whole = {1'b0, side_product} + (side_top ? {1'b0, side_k, 35'd0} : 57'd0);     //side_k x Z
reg [40:0] side_kz;                      //kz
wire signed [43:0] side_xy = {{4{xy_19[39]}}, xy_19};
wire signed [43:0] side_plus = $signed({3'd0, side_kz}) + side_xy;
wire signed [43:0] side_minus = $signed({3'd0, side_kz}) - side_xy;
wire side_out_now = side_plus[43] || side_minus[43];
reg side_x;                              //X is outside (move 22)
reg side_flag;                           //X or Y is outside (move 23)
reg side_late;                           //the same, three moves on (loaded on move 26)
reg side_later, side_latest;             //(2026-11-20) moves 29, 32
reg side_last;                           //the same, for the collector (loaded on move 35, read on move 36)

//===== Move 17: SCALE (these stay 3 moves, as the reciprocal's answer does) =====
wire [20:0] focal16 = {1'b0, focal, 4'd0};          //the zoom in 1/16 pixels
//(1/Z) x focal16, before shrinking.
// (2026-11-20, branch split-mult) ONE multiplier block now. Written as "recip_r * focal16" (36 x 21 bits, both never
// negative) it did not fit one block: 1/Z's 36 bits are one too many for the block's 36-bit SIGNED side. Gowin built
// two blocks (1/Z's bottom 26 bits x focal16, its top 10 bits x focal16) added together 26 places apart in plain
// logic, with the reciprocal's answer register packed into both (their A register): the same split form as the
// distance multiply below had (and got wrong on the board).
// Now: 1/Z's bottom 35 bits x focal16's 20 bits (its bit 20 is always 0) in one block, 1/Z on the KEPT wire
// s15_recip_low (the same one the distance multiply uses), so the block holds only its product register, on this
// station's enable. 1/Z's top bit's share is plain logic:
//   recip_r x focal16 = recip_r[34:0] x focal16[19:0] + 2^35 x (recip_r[35] ? focal16[19:0] : 0)
// The numbers are the same as before on every clock (test/split_mult_equal_tb.v checks the two forms).
reg [54:0] s15_rf_low;                              //1/Z's bottom 35 bits x focal16 (the block)
reg s15_rf_top;                                     //1/Z's bit 35: its share (focal16 x 2^35) is added below
wire [56:0] s15_rf = {2'd0, s15_rf_low} + (s15_rf_top ? {2'd0, focal16[19:0], 35'd0} : 57'd0);
//near x (1/Z), before shifting.
// (2026-11-20) ONE multiplier block now. Written as "near[26:0] * recip_r" (27 x 36 bits, both never negative) it did
// NOT fit one block, whatever the old comment here said: the block's two sides are SIGNED, so it holds 26 x 35 bits
// of numbers that are never negative. Gowin built two blocks (1/Z's bottom 26 bits x near, 1/Z's top 10 bits x near)
// and 37 adder cells that put the two products together 26 places apart: the "split multiply re-added with a shift"
// form it has got wrong before (lamp_light3, 2026-11-15). It also packed the reciprocal's answer register into both
// blocks (their A register, on the reciprocal's enable) with the product register on this station's enable.
// The board's wrong textured floor (LS_r2, 25,254 pixels) fits a wrong distance out of exactly this path, while
// Gowin's netlist simulates right: this change is the test of that.
// Now: the bottom 26 bits of near x the bottom 35 bits of 1/Z in one block (26 on its 27-bit side, 35 on its 36-bit
// side), both on KEPT wires so that no register of another part is packed into the block: the block has only its
// product register, on this station's enable. The two top bits' share is worked out in plain logic (s15_nz_top):
//   near x r = near[25:0] x r[34:0] + 2^26 x (near[26] ? r[34:0] : 0) + 2^35 x (r[35] ? near : 0)
// The numbers are the same as before on every clock; only what Gowin builds changes (as side_product above).
wire [25:0] s15_near_low /* synthesis syn_keep = 1 */;
wire [34:0] s15_recip_low /* synthesis syn_keep = 1 */;
assign s15_near_low = near_here[25:0];
assign s15_recip_low = recip_r[34:0];
reg [60:0] s15_nz_low;                              //near's bottom 26 bits x 1/Z's bottom 35 bits (the block)
reg [36:0] s15_nz_top;                              //the two top bits' share, in units of 2^26
wire [67:0] s15_nz = {7'd0, s15_nz_low} + {5'd0, s15_nz_top, 26'd0};
reg [5:0] s15_p;

//===== Moves 18, 19: TIMES (X, then Y); move 18: the depth =====
//The top bits of (1/Z) x focal16 (shifted down 21). Its bit 56 is ALWAYS 0, for every input, not only the ones that
//happen: recip_r < 2^36 and focal16 < 2^20, so the product is under 2^56. So 35 bits (55 - 21) hold it all, and
//{0, rf_top} is a 36-bit SIGNED number: it fits the block's 36-bit side (36 bits made it 37: Gowin split it).
wire [34:0] rf_top = s15_rf[55:21];
//X (then Y) x that.
// (2026-11-20, branch split-mult) TWO multiplier blocks, each in its plain form, added in plain logic. Written as
// "xy_wait * $signed({1'b0, rf_top})" (40 x 37 bits, signed) it needed four blocks, and Gowin split it on its own:
// four pieces (two MULT27X36, a MULTALU27X18 and a MULT12X12) added in plain logic, xy_wait's last register and
// s15_rf packed into them on two different enables. X is 40 bits (one block's signed side holds 27), so one block
// cannot do it whatever is written; two can, each fully inside one block:
//   X x rf = X[25:0] x rf + 2^26 x (X[39:26] x rf)
//   s16_pxy_low:  X's bottom 26 bits (never negative) x rf (never negative): 26 x 35 bits, one block
//   s16_pxy_high: X's top 14 bits (signed: they carry X's sign) x {0, rf} (signed): 14 x 36 bits, one block
// Both blocks' operands are on KEPT wires (no register of another station is packed into them: each holds only its
// product register, on this station's enable), and both products are on kept wires too, so that the add 26 places
// apart stays in plain logic (and is never made a block-to-block cascade: the form Gowin got wrong in lamp_light3,
// dropping the shift). The numbers are the same as before on every clock (test/split_mult_equal_tb.v).
wire [25:0] s16_x_low /* synthesis syn_keep = 1 */;
wire signed [13:0] s16_x_high /* synthesis syn_keep = 1 */;
wire [34:0] s16_rf /* synthesis syn_keep = 1 */;
assign s16_x_low = xy_wait[25:0];
assign s16_x_high = xy_wait[39:26];
assign s16_rf = rf_top;
reg [60:0] s16_pxy_low;                             //X's bottom 26 bits x rf (a block)
reg signed [49:0] s16_pxy_high;                     //X's top 14 bits x rf (a block)
wire [60:0] s16_low_kept /* synthesis syn_keep = 1 */;
wire signed [49:0] s16_high_kept /* synthesis syn_keep = 1 */;
assign s16_low_kept = s16_pxy_low;
assign s16_high_kept = s16_pxy_high;
wire signed [75:0] s16_pxy = $signed({s16_high_kept, 26'd0}) + $signed({15'd0, s16_low_kept});
reg [67:0] s16_z;                                   //the depth before it's capped: shifted by p's multiple of 8 only
reg [3:0] s16_fine;                                 //the rest of the shift (3 + p's bottom 3 bits): done in the next
//near x (1/Z) / 2^(3 + p) here; held to 2^32 - 1 at the most in the next station

//===== Moves 19 - 21: back to 1/16 pixel, rounded: product / 2^(14 + p) =====
//ROUND: + half of 2^(14 + p), so the shift rounds to the nearest instead of down
reg signed [75:0] s17_pxy;
reg [6:0] s17_shift;
reg [31:0] s17_z;
wire [67:0] s17_z_fine = s16_z >> s16_fine;          //this station's part of the depth shift
//SHIFT
reg signed [47:0] s18_d;

//===== Moves 21, 22: SCREEN (x: the middle + ; y: the middle -) =====
wire s19_is_x = (phase == 2'd2);                    //move 21 (and 24, 27 ...) is a phase-2 move
wire signed [47:0] sxy = s19_is_x ? (48'sd10240 + s18_d)       //640 x 16
                                  : (48'sd5760 - s18_d);       //360 x 16
reg signed [15:0] s19_s;
reg s19_bad_far;
//===== The waits to move LAST (delay_lut lines; 3 moves longer since 2026-11-18, for shine; 6 more since 2026-11-20, for the reflections) =====
//The depth and "too close" (they stay from move 19 / 20 to 22): read on move 22, out 8 moves later.
//The screen x and y come one behind the other: a line of LAST - 22 moves, then ONE more register (x_last): on move LAST the
//line gives y and the register holds x.
wire signed [15:0] s26_sy;               //station 26's numbers: the collector reads them
wire s26_bad_far_y;
reg [16:0] x_last;                       //{too far out, screen x}
wire signed [15:0] s26_sx = x_last[15:0];
wire s26_bad_far = x_last[16] || s26_bad_far_y;
wire [31:0] s26_z;
wire s26_bad_near;                       //closer than near, or beyond 2^36
wire s26_far;                            //beyond 2^36
delay_lut #(.WIDTH(34), .DELAY(LAST - 21), .START(4)) wait_z (.clk(clk), .advance(advance_c[3]), .in({far_wait, bad_wait, s17_z}),
                                           .out({s26_far, s26_bad_near, s26_z}));
delay_lut #(.WIDTH(17), .DELAY(LAST - 22), .START(5)) wait_screen (.clk(clk), .advance(advance_c[3]), .in({s19_bad_far, s19_s}),
                                                .out({s26_bad_far_y, s26_sy}));

//===== The collector =====
reg signed [15:0] c_x [0:1];
reg signed [15:0] c_y [0:1];
reg [31:0] c_z [0:1];
reg [31:0] c_colour0, c_colour1;         //corners 0 and 1's colours, waiting for corner 2 (plain registers, not a list)
reg c_bad_near, c_bad_far;
reg c_far, c_side;                       //(clipping) corners 0 and 1: one is beyond 2^36 / outside a side limit

//===== CLIPPING (2026-11-18): what happens to the triangle whose last corner is at the collector =====
//   a corner beyond 2^36                          dropped (clip_lost), as before
//   a corner too close or outside a side limit    into the clipper, to be cut ("diverting" starts)
//   "diverting" is on                             into the clipper's queue as it is, to come round in its turn
//   else, or a piece that came back               to setup, if it fits setup's numbers (as before)
wire tri_near = c_bad_near || s26_bad_near;      //a corner too close (or beyond 2^36: then tri_far says so)
wire tri_far = c_far || s26_far;
wire tri_side = c_side || side_last;
wire tri_fits_not = c_bad_far || s26_bad_far;
wire last_corner = full[LAST] && tag_last == 2'd2;
wire collect_divert = !re_last && !tri_far && (tri_near || tri_side || diverting);
wire collect_deliver = !tri_near && !tri_fits_not && (re_last || !(tri_side || diverting));
reg [3:0] originals;                     //triangles taken from the command processor that are not yet at the collector
wire clip_idle;
wire [15:0] clip_overflowed;             //the clipper's own count of shapes that grew too big
reg overflow_seen;                       //its bottom bit, last clock: a change = one more (it goes into clip_lost)
//the corner at the collector, as the clipper keeps it: {v, u, colour, Z, Y, X}; its u, v from the texture queue, or
//(2026-11-20) for a reflective triangle the light unit's (0 above their 19 / 18 bits)
wire reflective_last = ride_now[203];
wire [63:0] uv_light = {14'd0, reflect_v, 13'd0, reflect_u};
wire [63:0] uv_last = reflective_last ? uv_light
                    : (tag_last == 2'd0) ? ride_now[63:0] : (tag_last == 2'd1) ? ride_now[127:64] : ride_now[191:128];
reg [36:0] c_uv0, c_uv1;                 //(2026-11-20) corners 0 and 1's {v, u} from the light unit, waiting for corner 2
clipper clip (
    .clk(clk), .reset(reset), .near(near_here), .side_k(side_k),
    .in_write(advance_c[5] && full[LAST] && !re_last), .in_slot(tag_last),
    .in_corner({uv_last, colour_last, xy_22, c26_y, c26_x}),
    .in_commit(advance_c[5] && last_corner && collect_divert), .in_cut(tri_near || tri_side),
    .in_meta({ride_now[202:192], switches_last}),        //(not the reflective mark: a piece's u, v are its own)
    .oc_valid(oc_valid), .oc_take(oc_take), .oc_tag(oc_tag), .oc_x(oc_x), .oc_y(oc_y), .oc_z(oc_z),
    .oc_colour(oc_colour), .oc_u(oc_u), .oc_v(oc_v), .oc_meta(oc_meta),
    .idle(clip_idle), .overflowed(clip_overflowed)
);

assign busy = hold_full || (full != 0) || out_valid || diverting;

//===== The stations' numbers move up one when the line advances. No reset here: a station's numbers only matter
//when "full" says a corner is there, and "full" is reset. (With the reset in this block too, the chip needed
//"not reset AND advance" at every one of these thousands of registers: one long wire to all of them, too slow.)
//(copy 0) the tags, colours and switches riding along (delay_lut lines since 2026-11-17: see their declarations)
delay_lut #(.WIDTH(8), .DELAY(16), .START(6)) ride_1_16 (.clk(clk), .advance(advance_c[0]),
                                              .in(re_sel ? {1'b1, oc_meta[4:0], oc_tag}
                                                         : {1'b0, hold_fogged, hold_switches, feed}), .out(ride_16));
//(2026-11-20: LAST - 17 = 18 moves are too many for one line (16 at the most): two lines of 9)
wire [7:0] ride_25_half;
delay_lut #(.WIDTH(8), .DELAY(9), .START(7)) ride_17_25 (.clk(clk), .advance(advance_c[0]), .in(ride_16), .out(ride_25_half));
delay_lut #(.WIDTH(8), .DELAY(LAST - 26), .START(12)) ride_26_34 (.clk(clk), .advance(advance_c[0]), .in(ride_25_half), .out(ride_25));
//(the light unit's lit colour is loaded on the corner's move 29: it waits 6 moves, for move 35 = LAST; 2026-11-20)
delay_lut #(.WIDTH(32), .DELAY(LAST - 29), .START(13)) wait_colour (.clk(clk), .advance(advance_c[0]), .in(lit_colour), .out(colour_last));
always @(posedge clk) begin
    if (advance_c[0]) begin
        tag_last <= tag_before_last;
        switches_last <= ride_25[6:2];
        re_last <= ride_25[7];
    end
end

//(copy 1) moves 1 - 5
always @(posedge clk) begin
    if (advance_c[1]) begin
        //PRODUCTS: this move's row x the corner at the bottom of HOLD
        pr_0 <= turn(row_0) * vx;  pr_1 <= turn(row_1) * vy;  pr_2 <= turn(row_2) * vz;
        move_part <= re_sel ? re_part : {{8{row_move[31]}}, row_move};     //(a returning corner's X, Y, Z)

        //SUM
        s2 <= row_sum(pr_0, pr_1, pr_2, move_part);

        //NEAR, on the corner's move 5 (s2 = its Z; the reciprocal still gets a harmless number for a bad corner)
        if (phase == 2'd1) begin
            s3_distance <= s2_bad ? 36'h1_0000 : s2[35:0];
            w_bad3 <= s2_bad;
            w_far3 <= (s2 >= 40'sd68719476736);
        end
    end
end

//(copy 2) the waits alongside the reciprocal: the delay_lut lines wait_xy and wait_bad (above)

//(copy 3) moves 17 - 22
always @(posedge clk) begin
    if (advance_c[3]) begin
        //SCALE
        s15_rf_low <= s15_recip_low * focal16[19:0];      //(35 x 20 bits: ONE DSP block; see s15_rf's declaration)
        s15_rf_top <= recip_r[35];
        s15_nz_low <= s15_near_low * s15_recip_low;      //(26 x 35 bits: ONE DSP block; see s15_nz's declaration)
        s15_nz_top <= (near_here[26] ? {2'd0, recip_r[34:0]} : 37'd0) + (recip_r[35] ? {1'b0, near_here[26:0], 9'd0} : 37'd0);
        s15_p <= recip_p;

        //TIMES
        s16_pxy_low <= s16_x_low * s16_rf;                         //(26 x 35 bits: ONE DSP block)
        s16_pxy_high <= s16_x_high * $signed({1'b0, s16_rf});      //(14 x 36 bits, signed: ONE DSP block)
        //(the shift by 3 + p in two parts, 2026-11-12: here by 8 x p's top 3 bits, in the next station by 3 + its
        //bottom 3 bits; together exactly >> (3 + p). In one go it followed the multiply's adder in one tick: -0.2 ns)
        s16_z <= s15_nz >> {s15_p[5:3], 3'b000};
        s16_fine <= 4'd3 + {1'b0, s15_p[2:0]};

        //ROUND (s15_p still holds this corner's p on both of its moves here)
        s17_pxy <= s16_pxy + (76'sd1 <<< (6'd13 + s15_p));
        s17_shift <= 7'd14 + s15_p;
        s17_z <= (s17_z_fine > 68'hFFFF_FFFF) ? 32'hFFFF_FFFF : s17_z_fine[31:0];

        //SHIFT
        s18_d <= s17_pxy >>> s17_shift;

        //SCREEN
        s19_s <= sxy[15:0];
        s19_bad_far <= (sxy > 48'sd32000) || (sxy < -48'sd32000);

        //the screen x waits one move more than y
        x_last <= {s26_bad_far_y, s26_sy};
    end
end

//(copy 2) clipping, 2026-11-18: the side test and the camera-space X, Y on their way to the collector
always @(posedge clk) begin
    if (advance_c[2]) begin
        if (phase == 2'd1) begin
            side_product <= side_k * xy_wait[34:0];                        //move 20: xy_wait shows Z
            side_top <= xy_wait[35];
            side_flag <= side_x || side_out_now;                           //move 23: xy_19 shows Y
            side_late <= side_flag;                                        //move 26
            side_later <= side_late;                                       //move 29
            side_latest <= side_later;                                     //move 32
            side_last <= side_latest;                                      //move 35: for the collector on move 36
        end
        if (phase == 2'd2) side_kz <= side_whole[56:16];                   //move 21
        if (phase == 2'd0) side_x <= side_out_now;                         //move 22: xy_19 shows X
        c26_y <= xy_22;
        c26_x <= c26_y;
    end
end

//===== The copies' registers: the same rules as the originals (moved by the ORIGINAL "advance": 18 loads) =====
//  full[LAST] <= full[LAST - 1] on advance (reset 0); tag_last <= tag_before_last on advance (no reset: full masks it);
//  out_valid: cleared when setup takes the triangle, set when a whole, good triangle is collected (as below)
wire delivering = advance && last_corner && collect_deliver;
always @(posedge clk) begin
    if (advance) begin
        last_corner2_c <= {COPIES{tag_before_last == 2'd2}};
        last_corner2_l <= {4{tag_before_last == 2'd2}};
    end
    if (reset) begin
        last_full_c <= 0;  last_full_l <= 0;
        out_valid_c <= 0;  out_valid_l <= 0;
    end else begin
        if (advance) begin
            last_full_c <= {COPIES{full[LAST - 1]}};
            last_full_l <= {4{full[LAST - 1]}};
        end
        if (out_valid && out_ready) begin
            out_valid_c <= 0;  out_valid_l <= 0;
        end
        if (delivering) begin
            out_valid_c <= {COPIES{1'b1}};  out_valid_l <= 4'b1111;
        end
    end
end

always @(posedge clk) begin
    if (reset) begin
        hold_full <= 1'b0;
        full <= 0;
        out_valid <= 1'b0;
        ride_in <= 4'd0;
        ride_out <= 4'd0;
        dropped_near <= 0;
        dropped_too_far_out <= 0;
        clip_lost <= 0;
        overflow_seen <= 1'b0;
        re_active <= 1'b0;
        diverting <= 1'b0;
        originals <= 4'd0;
    end else begin
        //----- the matrix -----
        if (matrix_valid && matrix_ready) begin
            for (i = 0; i < 12; i = i + 1) m[i] <= matrix[i * 32 +: 32];
            normal_scale <= matrix[415:384];
        end
        if (lights_valid && lights_ready) begin
            ambient <= lights[23:0];
            sun_directions <= lights[215:24];
            sun_colours <= lights[311:216];
        end
        if (reflect_valid && reflect_ready) begin            //(2026-11-20) REFLECT SETUP
            reflect_frame <= reflect_setup[143:0];
            reflect_slot_1 <= reflect_setup[151:144];
            reflect_slot_2 <= reflect_setup[159:152];
            reflect_slot_3 <= reflect_setup[167:160];
            reflect_log2s <= reflect_setup[171:168];
        end
        if (lamps_valid && lamps_ready) begin
            lamp_positions <= {lamps[128 + 64 +: 32], lamps[128 + 32 +: 32], lamps[128 +: 32],
                               lamps[64 +: 32], lamps[32 +: 32], lamps[0 +: 32]};
            lamp_colours <= {lamps[128 + 96 +: 24], lamps[96 +: 24]};
            lamp_ranges <= {lamps[128 + 120 +: 4], lamps[120 +: 4]};
        end

        //----- setup takes the finished triangle -----
        if (out_valid && out_ready) out_valid <= 1'b0;

        //----- (clipping) "diverting" ends: the clipper is empty, no returning corner is half in, and every triangle
        //taken before it began has been collected. (It begins at the collector, below.) -----
        if (diverting && clip_idle && !re_active && originals == 4'd0) diverting <= 1'b0;

        //----- (clipping) triangles really lost: one the collector could neither hand on nor divert (below), or one
        //the clipper gave up on (its shape grew past 16 corners) -----
        overflow_seen <= clip_overflowed[0];
        clip_lost <= clip_lost + ((advance_c[5] && last_corner && !collect_divert && !collect_deliver) ? 32'd1 : 32'd0)
                               + ((clip_overflowed[0] != overflow_seen) ? 32'd1 : 32'd0);

        if (advance_c[5]) begin
            //----- (clipping) a corner back from the clipper goes in; a piece's texture numbers join the queue with
            //its last corner (never on the move a new triangle is taken: that is a phase-2 move, this a phase-0) -----
            if (re_feed) begin
                re_active <= 1'b1;
                if (oc_tag == 2'd0) re_uv[63:0] <= {oc_v, oc_u};
                if (oc_tag == 2'd1) re_uv[127:64] <= {oc_v, oc_u};
                if (oc_tag == 2'd2) begin
                    texture_ride[ride_in] <= {1'b0, oc_meta[15:5], oc_v, oc_u, re_uv};      //(a piece: not "reflective")
                    ride_in <= ride_in + 1'b1;
                end
            end
            if (oc_take) re_active <= 1'b0;
            originals <= originals + (take_triangle ? 4'd1 : 4'd0) - ((last_corner && !re_last) ? 4'd1 : 4'd0);

            //----- HOLD: take a new triangle, or feed the next corner -----
            if (take_triangle) begin
                hold_corners <= corners;
                hold_colour <= colour_in;
                hold_switches <= switches_in;
                hold_fogged <= fogged_in;
                hold_normals <= normals_in;
                hold_lit <= lit_in;
                hold_shine <= shine_in;
                hold_full <= 1'b1;
                feed <= 0;
                //(2026-11-20) a lit triangle with a reflect kind: textured with the kind's slot, its u, v from the light unit
                texture_ride[ride_in] <= {reflect_on, blend_in, textured_in || reflect_on, reflect_on ? reflect_slot : texture_slot_in,
                                          uvs_in};
                ride_in <= ride_in + 1'b1;
            end else if (corner_done && feed == 2'd2)
                hold_full <= 1'b0;
            if (corner_done && !take_triangle) begin
                feed <= feed + 1'b1;
                hold_corners <= hold_corners >> 96;        //the next corner slides to the bottom
                hold_colour <= hold_colour >> 32;          //  and its colour
                hold_normals <= hold_normals >> 30;        //  and its normal
            end

            //----- every station moves up one: station 1 gets the corner being fed -----
            full <= {full[LAST-1:1], feeding, 1'b0};

            //----- the collector: corners 0 and 1 wait; corner 2 completes the triangle -----
            if (full[LAST]) begin
                if (tag_last != 2'd2) begin
                    c_x[tag_last] <= s26_sx;  c_y[tag_last] <= s26_sy;  c_z[tag_last] <= s26_z;
                    if (tag_last == 2'd0) c_colour0 <= colour_last;
                    else                   c_colour1 <= colour_last;
                    if (tag_last == 2'd0) c_uv0 <= {reflect_v, reflect_u};
                    else                   c_uv1 <= {reflect_v, reflect_u};
                    if (tag_last == 2'd0) begin
                        c_bad_near <= s26_bad_near;
                        c_bad_far <= s26_bad_far;
                        c_far <= s26_far;
                        c_side <= side_last;
                    end else begin
                        c_bad_near <= c_bad_near || s26_bad_near;
                        c_bad_far <= c_bad_far || s26_bad_far;
                        c_far <= c_far || s26_far;
                        c_side <= c_side || side_last;
                    end
                end else begin
                    ride_out <= ride_out + 1'b1;          //this triangle's texture numbers leave the queue, kept or not
                    if (collect_divert) begin             //(clipping) into the clipper (it takes the corners itself)
                        diverting <= 1'b1;
                        if (tri_near) dropped_near <= dropped_near + 1;
                        else if (tri_side) dropped_too_far_out <= dropped_too_far_out + 1;
                    end else if (collect_deliver) begin   //(neither: the triangle is lost, counted in clip_lost above)
                        x0 <= c_x[0];  y0 <= c_y[0];  z0 <= c_z[0];
                        x1 <= c_x[1];  y1 <= c_y[1];  z1 <= c_z[1];
                        x2 <= s26_sx;  y2 <= s26_sy;  z2 <= s26_z;
                        colour <= {colour_last, c_colour1, c_colour0};   //corners 2, 1, 0
                        switches <= switches_last[3:0];
                        fogged <= switches_last[4];
                        {blend, textured, texture_slot} <= ride_now[202:192];
                        //(2026-11-20) a reflective triangle: the light unit's u, v (corners 0, 1 waited; corner 2's is here)
                        uvs <= reflective_last ? {14'd0, reflect_v, 13'd0, reflect_u, 14'd0, c_uv1[36:19], 13'd0, c_uv1[18:0],
                                                  14'd0, c_uv0[36:19], 13'd0, c_uv0[18:0]}
                                               : ride_now[191:0];
                        out_valid <= 1'b1;
                    end
                end
            end
        end
    end
end

endmodule
