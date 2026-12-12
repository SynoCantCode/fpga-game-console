// raster.v
// The GPU's rasterizer: draws ONE triangle into the tile memory (its drawing side), a quad (2 x 2 pixels) every clock.
// It gets the triangle's "recipe" from setup and only ADDS (no multiplying):
//   - 3 edge values: for each edge, E >= 0 means "on the inside of this edge". All 3 >= 0 = inside the triangle.
//     Given at the box's first pixel (top-left pixel of quad (box_qx0, box_qy0)), plus how much E changes for one
//     pixel to the right (a) and one pixel down (b)
//   - a depth plane: z at the same first pixel, and how it changes per pixel right (za) and down (zb).
//     Depth = 1 / distance, so bigger = closer; 0 = nothing drawn yet
//   - one colour (for now: textures and shading come later), and three switches
// It walks the triangle's box (in quads, inside this 64 x 32 tile) row by row.
// 2x ANTI-ALIASING (2026-11-12; was 4x): each pixel is tested at 2 sample points, so a quad has SLOTS = 8 SLOTS
// (slot = pixel x 2 + sample).
// card_prep hands over each slot's offsets from the quad's top-left pixel centre (edge values and depth), fixed for
// the whole triangle; here each slot's values are just the quad's value + its offset (one add). For each slot:
//   inside all 3 edges?  ->  closer than the stored depth?  ->  write colour and/or depth
// (The colour is the same for all of a triangle's slots; the write-out averages each pixel's 2 samples.)
//
// Four steps (a pipeline), so a new quad starts every clock:
//   WALK    (clock 1): the quad's edge values and depths for all of a quad's slots; ask tile_memory for the stored depths
//   LOAD    (clock 2): the stored depths arrive; caught in registers (reading the memory takes much of a clock)
//   COMPARE (clock 3): compare
//   WRITE   (clock 4): write what was decided (from registers: a short path)
// A new triangle can start right after the last quad of the one before (no gap).
// THE SPEED-UPS (2026-11-21, docs/RASTER_SPEEDUPS_PLAN.md section 9): before the walker reaches a GROUP of 4 quads
// it knows whether anything of the triangle can be drawn there; if not, it jumps over the group (or ends the row) in
// one clock: A, the GROUP JUMP (the group is outside an edge), and B, COARSE DEPTH (the group is behind what is
// already drawn there). Each has a switch (speed_a, speed_b: register MISC); both off = the walker of before, clock
// for clock. Only quads where nothing would be drawn are skipped, so the pictures are the same in all four settings.
//
// FORWARDING: memory answers a read with what it held on the tick the read was made. The three writes just before a
// quad's compare (one happening right now, the two that landed since that tick) aren't in that answer. If any of them
// was the same quad (triangles in a row touching it), the newest one's depths are used instead of memory's.
//
// Number formats (suggestions, easy to change): edge values 40-bit signed (setup works them out from positions in
// 1/16-pixel steps); depth 32-bit (unsigned for stored values, signed for the steps).
// Pixels: 0 = top-left of the quad, 1 = top-right (+1 x), 2 = bottom-left (+1 y), 3 = bottom-right (+1 x, +1 y).

module raster #(
    parameter SLOTS = 8                             //sample slots per quad: 4 pixels x 2 samples (2x anti-aliasing)
) (
    input wire clk,
    input wire reset,

    //===== The triangle: held while tri_valid = 1; taken on a tick where tri_ready = 1 =====
    input wire tri_valid,
    output wire tri_ready,
    input wire pause,                               //1 = the walker hands over NO quad on this tick (the texture
                                                    //  path's queue is nearly full); it goes on where it was
    input wire [4:0] box_qx0, box_qx1,              //the box, in quads (0 .. 31): first and last column
    input wire [4:0] box_qy0, box_qy1,              //                              first and last row
    input wire signed [39:0] e0, e1, e2,            //edge values at the box's first pixel
    input wire signed [39:0] a0, a1, a2,            //  their change for one pixel right
    input wire signed [39:0] b0, b1, b2,            //  their change for one pixel down
    input wire [31:0] z,                            //depth at the box's first pixel
    input wire signed [31:0] za, zb,                //  its change for one pixel right / down
    input wire [31:0] colour,                       //0xAARRGGBB (a flat triangle's one colour)
    input wire smooth,                              //1 = smooth shading: the colour planes below
    input wire fogged,                              //1 = fog this triangle (fog.v, at the colour lane's end)
    input wire [23:0] fog_colour,                   //the fog's settings (see fog.v): its colour 0xRRGGBB,
    input wire fog_table_write,                     //  and the table's write port
    input wire [7:0] fog_table_row,
    input wire [15:0] fog_table_word,
    input wire [127:0] colour_p,                    //  each channel's P at the box's first pixel (channel h at h x 32)
    input wire [127:0] colour_pa, colour_pb,        //  their change for one pixel right / down
    input wire depth_test,                          //1 = only draw where closer than what's there
    input wire depth_write,                         //1 = write the new depth (0 for see-through things)
    input wire colour_write,                        //1 = write the colour
    input wire [1:0] blend,                         //(transparency, 2026-11-19) the triangle's blend mode: it only rides
                                                    //  along with each quad to the texture outputs (blend.v uses it)
    input wire [3*SLOTS*28-1:0] slot_edge,             //each slot's edge offsets (edge k, slot t at (k x SLOTS + t) x 28)
    input wire [SLOTS*32-1:0] slot_depth,              //each slot's depth offset (slot t at t x 32)
    //(textures, 2026-11-16) the triangle's texture numbers, from card prep
    input wire textured,                            //1 = this triangle has a texture
    input wire [7:0] texture_slot,                  //  which one
    input wire [4:0] texture_shift,                 //  the triangle's shift s (U = (u x q) >> s)
    input wire texture_steep,                       //  "too steep": use the smallest mipmap
    input wire [26:0] tex_u, tex_v,                 //  the U and V planes at the box's first pixel (27 bits, wrapping, + 2^26)
    input wire signed [26:0] tex_ua, tex_ub,        //  U's change for one pixel right / down
    input wire signed [26:0] tex_va, tex_vb,        //  V's
    //(the speed-ups, 2026-11-21: THE GROUP JUMP AND COARSE DEPTH below) the triangle's numbers for them, from card prep
    input wire signed [39:0] g0, g1, g2,            //each edge's REACH at the box's first quad: its value there + the most
                                                    //  it grows over the 4 quads from there (8 slots each)
    input wire [31:0] z_reach,                      //the depth at the box's first quad + the most it grows over the group
                                                    //  the walker's next move reaches (wrapping like z)
    input wire z_safe,                              //1 = the depth plane can't wrap anywhere in this tile
    input wire [161:0] tex_lane,                    //(card prep's registers) the texture lane's numbers: {-q, q, A + B}
                                                    //  for U at [0 +: 81], V at [81 +: 81] (q = (A + B) / 4)
    input wire [4:0] first_bits,                    //(card prep's registers) [2:0] edge k's a > 0; [3] the box's first
                                                    //  quad starts a group; [4] the row has quads after that group
    input wire speed_a,                             //1 = A, the group jump, is on (register MISC bit 0)
    input wire speed_b,                             //1 = B, coarse depth, is on (register MISC bit 1)
    input wire swap,                                //1 for one clock: the tile memory's sides swap (a new tile starts)
    output wire busy,                               //1 = still drawing (don't swap the tile memory)

    //===== Textures: each quad's texture positions, 24 ticks after the walker was at it (its colour write + 6) =====
    output reg [SLOTS-1:0] tex_drawn,               //which of the quad's slots are drawn (the colour write's mask)
    output reg [9:0] tex_quad,                      //which quad
    output wire [31:0] tex_colour,                  //its one colour (as at the colour write; all 4 pixels have it, 2026-11-17)
                                                    //  (2026-11-18: a TEXTURED quad's is only made dimmer by the fog: fog.v, THE SPLIT)
    output wire [31:0] tex_fog,                     //  (2026-11-18) with it: the fog's own part 0xRRGGBB (bits 23 - 0), added by
                                                    //  the texture path after the texture; and the grey (bits 31 - 24) a
                                                    //  "texture only" slot's texture is multiplied by
    output wire [1:0] tex_blend,                    //  (2026-11-19) its triangle's blend mode
    output wire tex_textured,                       //1 = its triangle has a texture
    output wire [7:0] tex_slot,                     //  which one
    output wire [3:0] tex_level,                    //  the mipmap level (before the texture's own last level limits it)
    output wire [4*22-1:0] tex_pu, tex_pv,          //  pixel i's u and v at [i x 22]: signed, 1/256 texel

    //===== To tile_memory's drawing side (SLOTS slots: slot t's 32 bits at t x 32) =====
    output wire [9:0] draw_read_quad,
    input wire [SLOTS*32-1:0] draw_read_depth,
    output wire [9:0] draw_write_quad,
    output wire [9:0] colour_write_quad,            //the colour writes' own quad (COLOUR_DELAY ticks after the depth's)
    output wire [SLOTS-1:0] colour_write_enable,
    output wire [SLOTS-1:0] depth_write_enable,
    output wire [SLOTS*32-1:0] draw_write_colour,
    output wire [SLOTS*32-1:0] draw_write_depth
);

//==================================================================================================================
//  The triangle being walked: its steps and settings (kept from the moment it's taken)
//==================================================================================================================
reg signed [39:0] step_a [0:2];      //per edge: one pixel right
reg signed [39:0] step_b [0:2];      //per edge: one pixel down
reg signed [31:0] step_za, step_zb;
reg [31:0] tri_colour;
reg tri_smooth;
reg tri_fogged;
reg [127:0] step_ca, step_cb;     //smooth: each colour plane's change per pixel right / down (channel h at h x 32)
reg tri_depth_test, tri_depth_write, tri_colour_write;
reg [1:0] tri_blend;
reg [4:0] first_qx, last_qx, last_qy;
reg [3*SLOTS*28-1:0] tri_slot_edge;     //the slots' offsets (fixed for the whole triangle)
reg [SLOTS*32-1:0] tri_slot_depth;
reg tri_textured;
reg signed [26:0] step_ua, step_ub, step_va, step_vb;     //textures: the U and V planes' change per pixel right / down
reg [80:0] lane_u, lane_v;           //(2026-11-21 final) the texture lane's numbers from card prep: {-q, q, A + B}
reg [3:0] tri_number;                //which place of the texture list below holds this triangle's numbers
//(the speed-ups, 2026-11-21) what the group jump and coarse depth know about the triangle
reg [2:0] tri_grows;                 //edge k's value grows to the right (its a > 0): when a group is outside it, the
                                     //  triangle is still ahead on the row (jump); otherwise it is behind (end the row)
reg tri_aligned0;                    //the box's first quad starts a group (its qx is a multiple of 4)
reg tri_more0;                       //  and each row has quads after that group (qx0 + 3 < qx1)
reg tri_z_safe;                      //its depth plane can't wrap anywhere in this tile (card prep): B may use it

//==================================================================================================================
//  Step 1: WALK. Where we are, and the edge values and depth at the current quad's top-left pixel
//==================================================================================================================
reg walking;
reg [4:0] qx, qy;
reg signed [39:0] e_now [0:2];       //edge values at this quad
reg signed [39:0] e_row [0:2];       //edge values at the first quad of this row (to start the next row from)
reg [31:0] z_now, z_row;
reg [127:0] cp_now, cp_row;          //smooth: each channel's P at this quad / the row's first quad
reg [26:0] u_now, u_row;             //textures: the U plane at this quad / the row's first quad (27 bits, wrapping)
reg [26:0] v_now, v_row;
//(the speed-ups, 2026-11-21) the same, a GROUP ahead (THE GROUP JUMP AND COARSE DEPTH below)
reg signed [32:0] g_now [0:2];       //edge k's REACH here: its value at this quad + the most it grows over the 4 quads
                                     //  from here (8 slots each). Below 0: the whole group is outside edge k
reg signed [32:0] g_row [0:2];       //  the same at the row's first quad
                                     //(33 bits, 2026-11-21 slim: see REACH_33 below)
reg [31:0] zg_now, zg_row;           //the depth's reach here / at the row's first quad: the depth at this quad + the
                                     //  most it grows over the group the walker's NEXT move reaches

//Where the walker is in the box, as two ready-made bits (kept up to date as it steps), so "last quad?" doesn't need
//two compares first: it decides whether a new triangle is taken, which loads hundreds of registers (too long for
//100 MHz on the chip with the compares in front)
reg at_row_end;                      //qx is the row's last quad
reg on_last_row;                     //qy is the box's last row of quads
//(the speed-ups, 2026-11-21: worked out ONE MOVE AHEAD, as at_row_end: see THE GROUP JUMP AND COARSE DEPTH)
reg skip_here = 1'b0;                //THE ROW ENDS HERE: nothing of the triangle from this quad to the row's end can be
                                     //  drawn. This quad is not handed over; the next one is the next row's first
reg jump_here = 1'b0;                //JUMP: nothing of the 4 quads from here (a whole group) can be drawn. None of them
                                     //  is handed over; the next quad is 4 to the right
wire end_here = at_row_end || skip_here;     //this clock is the row's last
//(PAUSE, 2026-11-17: while pause = 1 the walker stands still and its quad is not handed over (test_valid stays 0):
// so the quad it is at is not "the last quad done" either)
//(A HOP, 2026-11-18: "pause" is a register in the texture path, and the walker's "take" (726 loads) hangs on it:
// build OC_r0 had 7.3 - 8.2 ns of wire from that register to here, 68 failing paths. It now lands in a register of
// the raster's own first (pause_here) and the walker listens to that: the long wire has a clock to itself. The
// walker stops one clock later: one more quad is handed over. The texture path asks at 448 of 512 places, so 64
// are free for the quads on their way; the tests with a full queue decide.)
reg pause_here = 1'b0;
always @(posedge clk) pause_here <= pause;
wire last_quad = walking && !pause_here && end_here && on_last_row;

//A new triangle can be taken when nothing is walked, or on the last quad of the current one
assign tri_ready = !walking || last_quad;
wire take = tri_valid && tri_ready;


//==================================================================================================================
//  THE GROUP JUMP (A) AND COARSE DEPTH (B): the raster speed-ups (2026-11-21, docs/RASTER_SPEEDUPS_PLAN.md)
//==================================================================================================================
//Half of the walker's clocks went on quads with nothing of the triangle in them (a triangle fills at most half of its
//box), and in a city drawn nearest-first a quarter on quads the depth test then threw away. So the walker knows,
//before it reaches a GROUP (4 quads side by side = 8 x 2 pixels), whether anything of the triangle can be drawn there.
//If nothing can, it spends 1 clock there instead of 4: it JUMPS over the group (to 4 quads on), or ENDS THE ROW when
//nothing more of the row can be drawn. Only quads where nothing would be drawn are skipped: the quads handed on,
//their order and the picture are exactly as before (test/raster_speed_tb.v runs the raster of before beside this one).
//WHEN NOTHING OF A GROUP CAN BE DRAWN:
//   A (speed_a): the group is wholly OUTSIDE one edge. An edge's value grows by a per pixel right and b per pixel
//      down, so over the 4 quads x 8 slots from a quad its biggest value is the value at the quad + R, where
//      R = max(0, 6a) + max(0, a) + max(0, b) + |the samples' offset| (card prep works out e + R at the box's first
//      quad: g0 .. g2, the REACH). Reach below 0 = every slot of the group outside. a > 0: the triangle is still ahead
//      on this row: jump. a <= 0: it is behind: end the row. The row also ends when the group reaches its end.
//   B (speed_b): every sample of the triangle in the group would FAIL THE DEPTH TEST. Each quad of the tile has a FAR
//      BOUND (THE FAR BOUNDS below: at or below the top 16 bits of its 8 stored depths); the group's is the smallest
//      of its 4. The triangle's depth over the group is at most its depth REACH (zg_now: the depth at the quad + the
//      most it grows over the group; card prep: z_reach). Its top 16 bits below the group's bound: every sample is
//      farther than what is stored (bigger = closer), so none is drawn. Only for triangles with the depth test, whose
//      plane can't wrap in the tile (z_safe: so the reach is a true upper bound), and only while no triangle WITHOUT
//      the depth test has been taken in this tile (it may move depths farther: "lowered").
//   Jumps start only at a quad whose qx is a multiple of 4 (the groups the far bounds keep) and only over a whole
//   group with more of the row after it; the quads of a group at the box's edges are walked one by one (A may still
//   end the row there).
//ONE MOVE AHEAD (timing: the walker is the chip's slowest place). The walker's choice steers hundreds of registers, so
//it is made from ready-made bits, like at_row_end: skip_here and jump_here (and their copies) are worked out on the
//clock BEFORE, for each place the walker can go next (one quad on, 4 quads on, the next row's first quad, a new
//triangle's first quad); the walker keeps the ones of the place it goes to. Each place's edge test is one add (the
//reach + the step to that place) and its sign bit; the depth test a 16-bit compare of registers.
//WHAT CAN'T BE KNOWN AHEAD: B for the moves from a row's (or a new triangle's) first 3 places (their far bounds are
//read 3 clocks before they are used): those groups are walked (or jumped by A).

//----- A: the edges' reaches at each next place: one add each; its sign bit = the group from there is outside -----
//REACH_33 (2026-11-21 slim: 33 bits, not 40). Only the reach's SIGN is ever used. A card's steps a, b are 24-bit
//numbers (|a|, |b| < 2^23), so while a triangle is walked in a tile its reach moves by at most 62 |a| + 30 |b| + 8 |a|
//(31 quads right, 15 down, one jump looked at past the row) < 2^30. A new triangle's reach is taken in CLAMPED to
//-2^31 .. 2^31 - 1: a reach that was outside that range keeps its sign through the whole walk (it can't move 2^31),
//and one inside it is exact. So every sign is the 40-bit one, and the sums stay inside 33 bits (|g| < 2^31 + 2^30).
//(The steps: their low 33 bits are their whole value.)
function signed [32:0] clamp33(input signed [39:0] g);
    clamp33 = (g > 40'sh00_7FFF_FFFF) ? 33'sh0_7FFF_FFFF : (g < -40'sh00_8000_0000) ? -33'sh0_8000_0000 : g[32:0];
endfunction
wire signed [32:0] g_at_step [0:2];          //one quad on
wire signed [32:0] g_at_jump [0:2];          //4 quads on
wire signed [32:0] g_at_down [0:2];          //the next row's first quad
wire [2:0] out_step, out_jump, out_down;     //edge k's sign bit at [k]
genvar re;
generate for (re = 0; re < 3; re = re + 1) begin : reach
    wire signed [32:0] a33 = step_a[re][32:0];
    wire signed [32:0] b33 = step_b[re][32:0];
    assign g_at_step[re] = g_now[re] + (a33 <<< 1);
    assign g_at_jump[re] = g_now[re] + (a33 <<< 3);
    assign g_at_down[re] = g_row[re] + (b33 <<< 1);
    assign out_step[re] = g_at_step[re][32];
    assign out_jump[re] = g_at_jump[re][32];
    assign out_down[re] = g_at_down[re][32];
end endgenerate
//a new triangle's first quad: card prep's reaches, and where the box starts
wire [2:0] out_take = {g2[39], g1[39], g0[39]};
//(2026-11-21 final: worked out by card prep, in its registers: these were tests on the card's numbers right here, with
// the wire from the controller's card register in front of them; build RX_anchor: -2.75 ns into skip_c)
wire [2:0] grows_take = first_bits[2:0];
wire aligned_take = first_bits[3];
wire more_take = first_bits[4];

//----- where the next places are in the row (small adds and compares of qx) -----
wire aligned_step = (qx[1:0] == 2'd3);                        //the next quad starts a group
wire more_step = ({1'b0, qx} + 6'd4 < {1'b0, last_qx});       //  and the row has quads after that group
wire more_jump = ({1'b0, qx} + 6'd7 < {1'b0, last_qx});       //the same for 4 quads on (a jump lands on a group's start)

//A's two answers for the group at a place: END THE ROW (it is outside an edge that only gets worse to the right, or
//outside any edge and it reaches the row's end) or JUMP (outside an edge, it starts a group, more of the row after it)
function a_ends(input [2:0] outside, input [2:0] grows, input more);
    a_ends = ((outside & ~grows) != 3'd0) || ((outside != 3'd0) && !more);
endfunction
function a_jumps(input [2:0] outside, input aligned, input more);
    a_jumps = (outside != 3'd0) && aligned && more;
endfunction

//----- B: is the group after the walker's hidden? (it is the one a move to a group's start reaches) -----
wire hidden_ahead;                   //the group after the walker's is behind its far bound (THE FAR BOUNDS: worked
                                     //  out from a read 3 clocks ago, the compare made last clock)
reg next_bound_good = 1'b0;          //  that read belongs to this row of this triangle (the walker changed neither)
reg [1:0] row_moved = 2'b00;         //  (the walker changed its row or triangle 1 / 2 clocks before)
reg lowered = 1'b0;                  //a triangle WITHOUT the depth test but with the depth write was taken in this tile
wire hidden_next = speed_b && tri_depth_test && tri_z_safe && !lowered && next_bound_good && hidden_ahead;

//----- each next place's two ready-made bits (the walker keeps the ones of the place it goes to) -----
wire skip_take = speed_a && a_ends(out_take, grows_take, more_take);
wire jump_take = speed_a && a_jumps(out_take, aligned_take, more_take);
wire skip_down = speed_a && a_ends(out_down, tri_grows, tri_more0);
wire jump_down = speed_a && a_jumps(out_down, tri_aligned0, tri_more0);
wire skip_step = (speed_a && a_ends(out_step, tri_grows, more_step)) || (hidden_next && aligned_step && !more_step);
wire jump_step = (speed_a && a_jumps(out_step, aligned_step, more_step)) || (hidden_next && aligned_step && more_step);
wire skip_jump = (speed_a && a_ends(out_jump, tri_grows, more_jump)) || (hidden_next && !more_jump);
wire jump_jump = (speed_a && a_jumps(out_jump, 1'b1, more_jump)) || (hidden_next && more_jump);

//----- THE WALKER'S REGISTERS, loaded and stepped by 8 COPIES of "take" and "step" (2026-11-18) -----
//"take" (a new triangle is taken) is made from at_row_end, on_last_row, walking and the pause, and with "step" it
//steered every register of the walker: 726 loads, over wires of 8.2 - 8.8 ns of the clock's 12.5 (builds OC_r0 and
//OC_r2: the worst wire in both). The four small bits it is made from are kept 8 times over (syn_preserve: Gowin
//must not make them one again); copy c works out its own take_c[c], go_c[c] (a step is made) and row_c[c] (the
//step is to the next row) and steers one part of the registers. Every copy holds what the walker's own four bits
//hold, on every clock: they are loaded and stepped by the same rules from the same numbers.
//(These registers are not held by reset as they were: while reset is on nothing is walked and nothing reads them.)
//(2026-11-21, the speed-ups: the copies keep skip_here and jump_here too (copy c's skip_c, jump_c), and a third kind
// of move, the JUMP (jmp_c: 4 quads on); "the row ends" (row_c) is now at_row_end OR skip_here. (2026-11-21 slim: no
// 9th copy any more: copy 1 steers the edges' reaches, copy 3 the depth's.) A 9th copy steered the
// reaches. Both switches off: skip and jump stay 0, and every copy does what it did before.)
localparam TC = 8;
wire [TC-1:0] take_c, go_c, row_c, jmp_c;
genvar tc;
generate for (tc = 0; tc < TC; tc = tc + 1) begin : walker_copy
    (* syn_preserve = 1 *) reg walking_c;
    (* syn_preserve = 1 *) reg pause_c = 1'b0;
    (* syn_preserve = 1 *) reg row_end_c;
    (* syn_preserve = 1 *) reg last_row_c;
    (* syn_preserve = 1 *) reg skip_c = 1'b0;
    (* syn_preserve = 1 *) reg jump_c = 1'b0;
    wire end_c = row_end_c || skip_c;                              //the row's last clock
    wire last_quad_c = walking_c && !pause_c && end_c && last_row_c;
    assign take_c[tc] = tri_valid && (!walking_c || last_quad_c);
    assign go_c[tc] = walking_c && !pause_c && !last_quad_c;      //a step is made (not the last quad's)
    assign row_c[tc] = end_c;                                      //  to the next row
    assign jmp_c[tc] = jump_c;                                     //  else 4 quads on (else one)
    always @(posedge clk) begin
        pause_c <= pause;
        if (reset)
            walking_c <= 1'b0;
        else if (take_c[tc]) begin
            row_end_c <= (box_qx0 == box_qx1);
            last_row_c <= (box_qy0 == box_qy1);
            skip_c <= skip_take;  jump_c <= jump_take;
            walking_c <= 1'b1;
        end else if (walking_c && !pause_c) begin
            if (last_quad_c)
                walking_c <= 1'b0;
            else if (end_c) begin
                row_end_c <= (first_qx == last_qx);
                last_row_c <= (qy + 1'b1 == last_qy);
                skip_c <= skip_down;  jump_c <= jump_down;
            end else if (jump_c) begin
                row_end_c <= (qx + 3'd4 == last_qx);
                skip_c <= skip_jump;  jump_c <= jump_jump;
            end else begin
                row_end_c <= (qx + 1'b1 == last_qx);
                skip_c <= skip_step;  jump_c <= jump_step;
            end
        end
    end
end endgenerate

//the walker's own state: where it is
integer k;
always @(posedge clk) begin
    if (reset) begin
        walking <= 1'b0;
        tri_number <= 4'd0;
    end else if (take) begin
        tri_number <= tri_number + 4'd1;         //(its numbers go into that place of the texture list on this tick)
        //the new triangle: start at the box's first quad
        first_qx <= box_qx0;  last_qx <= box_qx1;  last_qy <= box_qy1;
        qx <= box_qx0;  qy <= box_qy0;
        at_row_end <= (box_qx0 == box_qx1);
        on_last_row <= (box_qy0 == box_qy1);
        skip_here <= skip_take;  jump_here <= jump_take;
        walking <= 1'b1;
    end else if (walking && !pause_here) begin
        if (last_quad) begin
            walking <= 1'b0;                         //done (no new triangle was waiting)
        end else if (end_here) begin
            //next row of quads
            qx <= first_qx;
            qy <= qy + 1'b1;
            at_row_end <= (first_qx == last_qx);
            on_last_row <= (qy + 1'b1 == last_qy);
            skip_here <= skip_down;  jump_here <= jump_down;
        end else if (jump_here) begin
            //(speed-ups) over a group: 4 quads to the right
            qx <= qx + 3'd4;
            at_row_end <= (qx + 3'd4 == last_qx);
            skip_here <= skip_jump;  jump_here <= jump_jump;
        end else begin
            //next quad to the right
            qx <= qx + 1'b1;
            at_row_end <= (qx + 1'b1 == last_qx);
            skip_here <= skip_step;  jump_here <= jump_step;
        end
    end
end

//copy 0: the 3 edge values (next row: 2 pixels down from the row's first quad; next quad: 2 pixels right; the
//doubling is a shift, just wiring; (2026-11-21) a jump: 8 pixels right, the step x 8 picked in front of the same add)
always @(posedge clk) begin
    if (take_c[0]) begin
        e_now[0] <= e0;  e_now[1] <= e1;  e_now[2] <= e2;
        e_row[0] <= e0;  e_row[1] <= e1;  e_row[2] <= e2;
    end else if (go_c[0]) begin
        if (row_c[0]) begin
            for (k = 0; k < 3; k = k + 1) begin
                e_row[k] <= e_row[k] + (step_b[k] <<< 1);
                e_now[k] <= e_row[k] + (step_b[k] <<< 1);
            end
        end else begin
            for (k = 0; k < 3; k = k + 1)
                e_now[k] <= e_now[k] + (jmp_c[0] ? (step_a[k] <<< 3) : (step_a[k] <<< 1));
        end
    end
end
//copy 1: the edges' steps; (2026-11-21, the speed-ups) the edges' REACHES, stepped like the edge values they reach
//from (a step, a jump, the next row), and what A knows of the triangle
always @(posedge clk) begin
    if (take_c[1]) begin
        step_a[0] <= a0;  step_a[1] <= a1;  step_a[2] <= a2;
        step_b[0] <= b0;  step_b[1] <= b1;  step_b[2] <= b2;
        g_now[0] <= clamp33(g0);  g_now[1] <= clamp33(g1);  g_now[2] <= clamp33(g2);
        g_row[0] <= clamp33(g0);  g_row[1] <= clamp33(g1);  g_row[2] <= clamp33(g2);
        tri_grows <= grows_take;  tri_aligned0 <= aligned_take;  tri_more0 <= more_take;
    end else if (go_c[1]) begin
        if (row_c[1]) begin
            for (k = 0; k < 3; k = k + 1) begin
                g_row[k] <= g_at_down[k];
                g_now[k] <= g_at_down[k];
            end
        end else begin
            for (k = 0; k < 3; k = k + 1)
                g_now[k] <= jmp_c[1] ? g_at_jump[k] : g_at_step[k];
        end
    end
end
//copy 2: the slots' edge offsets
always @(posedge clk) if (take_c[2]) tri_slot_edge <= slot_edge;
//copy 3: the depth; (2026-11-21, the speed-ups) the depth's REACH (stepped like the depth), what B knows of the
//triangle, whether the far bound in hand is this row's, and "lowered"
always @(posedge clk) begin
    if (take_c[3]) begin
        tri_slot_depth <= slot_depth;
        step_za <= za;  step_zb <= zb;
        z_now <= z;  z_row <= z;
        zg_now <= z_reach;  zg_row <= z_reach;
        tri_z_safe <= z_safe;
    end else if (go_c[3]) begin
        if (row_c[3]) begin
            z_row <= z_row + (step_zb <<< 1);
            z_now <= z_row + (step_zb <<< 1);
            zg_row <= zg_row + (step_zb <<< 1);
            zg_now <= zg_row + (step_zb <<< 1);
        end else begin
            z_now <= z_now + (jmp_c[3] ? (step_za <<< 3) : (step_za <<< 1));
            zg_now <= zg_now + (jmp_c[3] ? (step_za <<< 3) : (step_za <<< 1));
        end
    end
    //the far bounds in hand were read 3 clocks before they are used: good when the walker changed neither its row
    //nor its triangle on any of those clocks
    row_moved <= {row_moved[0], take_c[3] || (go_c[3] && row_c[3])};
    next_bound_good <= !(take_c[3] || (go_c[3] && row_c[3])) && (row_moved == 2'b00);
    //"lowered": from a triangle without the depth test that writes depths, to the tile's end (the swap)
    if (reset) lowered <= 1'b0;
    else if (take_c[3] && depth_write && !depth_test) lowered <= 1'b1;
    else if (swap) lowered <= 1'b0;
end
//copy 4: the smooth colour's planes
always @(posedge clk) begin
    if (take_c[4]) begin
        cp_now <= colour_p;  cp_row <= colour_p;
    end else if (go_c[4]) begin
        if (row_c[4]) begin
            for (k = 0; k < 4; k = k + 1) begin
                cp_row[k * 32 +: 32] <= cp_row[k * 32 +: 32] + (step_cb[k * 32 +: 32] << 1);
                cp_now[k * 32 +: 32] <= cp_row[k * 32 +: 32] + (step_cb[k * 32 +: 32] << 1);
            end
        end else begin
            for (k = 0; k < 4; k = k + 1)
                cp_now[k * 32 +: 32] <= cp_now[k * 32 +: 32] + (jmp_c[4] ? (step_ca[k * 32 +: 32] << 3) : (step_ca[k * 32 +: 32] << 1));
        end
    end
end
//copy 5: the colour's steps and the triangle's settings
always @(posedge clk) if (take_c[5]) begin
    tri_colour <= colour;
    tri_smooth <= smooth;  step_ca <= colour_pa;  step_cb <= colour_pb;
    tri_fogged <= fogged;
    tri_depth_test <= depth_test;  tri_depth_write <= depth_write;  tri_colour_write <= colour_write;
    tri_blend <= blend;
end
//copy 6: the texture's U and V planes
always @(posedge clk) begin
    if (take_c[6]) begin
        tri_textured <= textured;
        step_ua <= tex_ua;  step_ub <= tex_ub;  step_va <= tex_va;  step_vb <= tex_vb;
        lane_u <= tex_lane[80:0];  lane_v <= tex_lane[161:81];
        u_now <= tex_u;  u_row <= tex_u;
        v_now <= tex_v;  v_row <= tex_v;
    end else if (go_c[6]) begin
        if (row_c[6]) begin
            u_row <= u_row + {step_ub[25:0], 1'b0};
            u_now <= u_row + {step_ub[25:0], 1'b0};
            v_row <= v_row + {step_vb[25:0], 1'b0};
            v_now <= v_row + {step_vb[25:0], 1'b0};
        end else begin
            u_now <= u_now + (jmp_c[6] ? {step_ua[23:0], 3'b000} : {step_ua[25:0], 1'b0});
            v_now <= v_now + (jmp_c[6] ? {step_va[23:0], 3'b000} : {step_va[25:0], 1'b0});
        end
    end
end
//(copy 7: the texture list's write, further down)

//Each slot's own values: the quad's top-left pixel-centre values + the slot's offsets (one add each)
wire [SLOTS-1:0] in_triangle;             //1 = this slot's sample is inside all 3 edges
wire [SLOTS*32-1:0] lane_z;                 //each slot's depth

genvar l;
generate
    for (l = 0; l < SLOTS; l = l + 1) begin : slot
        wire signed [39:0] edge0 = e_now[0] + $signed(tri_slot_edge[(0 * SLOTS + l) * 28 +: 28]);
        wire signed [39:0] edge1 = e_now[1] + $signed(tri_slot_edge[(1 * SLOTS + l) * 28 +: 28]);
        wire signed [39:0] edge2 = e_now[2] + $signed(tri_slot_edge[(2 * SLOTS + l) * 28 +: 28]);

        //inside = all three >= 0 = none of their sign bits set (a 3-input NOR gate)
        assign in_triangle[l] = !(edge0[39] | edge1[39] | edge2[39]);

        assign lane_z[l * 32 +: 32] = z_now + tri_slot_depth[l * 32 +: 32];
    end
endgenerate

//Ask tile_memory for this quad's stored depths (they arrive on the next tick)
assign draw_read_quad = {qy, qx};

//==================================================================================================================
//  Between the steps: what the TEST step needs about this quad (registers)
//==================================================================================================================
reg test_valid;
reg [9:0] test_quad;
reg [SLOTS-1:0] test_inside;
//2026-11-17: the colour lane's PICK choices, worked out from the edge tests on the clock test_inside is loaded (they
//were worked out from test_inside one clock later, in front of a 4-way pick and an adder: one signal drove 516
//things over wires up to 11 ns in the first routed textures build). The same values on the same clock, from
//registers; one copy per colour channel so each sits by its own adder.
reg [2:0] quad_pick;                          //the quad's first inside slot
reg centre_inside;                            //pixel 0's sample 1 and pixel 3's sample 0 are inside
(* syn_preserve = 1 *) reg [7:0] pick_pixel_c;     //channel h's copy at [h x 2]: the pixel the colour is taken in
(* syn_preserve = 1 *) reg [3:0] pick_add_c;       //sample 1 / the centre: down-right of the pixel's centre
(* syn_preserve = 1 *) reg [3:0] pick_centre_c;
wire [2:0] pick_now = first_inside(in_triangle);
wire centre_now = in_triangle[1] && in_triangle[6];
reg [SLOTS*32-1:0] test_z;
reg [31:0] test_colour;
reg test_depth_test, test_depth_write, test_colour_write;

always @(posedge clk) begin
    if (reset)
        test_valid <= 1'b0;
    else
        test_valid <= walking && !pause_here && !skip_here && !jump_here;     //(a skip or a jump hands over nothing)
    test_quad <= {qy, qx};
    test_inside <= in_triangle;
    quad_pick <= pick_now;
    centre_inside <= centre_now;
    pick_pixel_c <= {4{centre_now ? 2'd0 : pick_now[2:1]}};
    pick_add_c <= {4{centre_now || pick_now[0]}};
    pick_centre_c <= {4{centre_now}};
    test_z <= lane_z;
    test_colour <= tri_colour;               //carried along: the next triangle may already be taken
    test_depth_test <= tri_depth_test;
    test_depth_write <= tri_depth_write;
    test_colour_write <= tri_colour_write;
end

//==================================================================================================================
//  Step 2: LOAD (the stored depths arrive and are caught in registers, with everything else about the quad)
//==================================================================================================================
reg c_valid;
reg [9:0] c_quad;
reg [SLOTS-1:0] c_inside;
reg [SLOTS*32-1:0] c_z;
reg [SLOTS*32-1:0] c_memory;                //the depths memory answered
reg [31:0] c_colour;
reg c_depth_test, c_depth_write, c_colour_write;

always @(posedge clk) begin
    c_valid <= reset ? 1'b0 : test_valid;
    c_quad <= test_quad;
    c_inside <= test_inside;
    c_z <= test_z;
    c_memory <= draw_read_depth;
    c_colour <= test_colour;
    c_depth_test <= test_depth_test;
    c_depth_write <= test_depth_write;
    c_colour_write <= test_colour_write;
end

//==================================================================================================================
//  Step 3: COMPARE
//==================================================================================================================
//FORWARDING from the three writes before (memory hadn't got them when it was read):
//  the WRITE step's quad (being written this very clock), and the two quads written on the two ticks before
reg w_valid;                         //step 4's registers (declared here, used for forwarding)
reg [9:0] w_quad;
reg [SLOTS-1:0] w_colour_enable, w_depth_enable;
reg [31:0] w_colour;
reg [SLOTS*32-1:0] w_depth;
reg w_depth_test;                    //(2026-11-21) the quad's triangle has the depth test (for THE FAR BOUNDS)

reg [9:0] last_write_quad;           //the write that landed on the last tick
reg [SLOTS-1:0] last_depth_written;
reg [SLOTS*32-1:0] last_depth;
reg [9:0] last2_write_quad;          //the write that landed on the tick before that
reg [SLOTS-1:0] last2_depth_written;
reg [SLOTS*32-1:0] last2_depth;

wire [SLOTS-1:0] pass;                    //1 = this slot's sample gets drawn

generate
    for (l = 0; l < SLOTS; l = l + 1) begin : test
        //the stored depth is the newest of (the write now, the last two writes, memory). All four compares are
        //done side by side, and then the right yes/no is picked (a 1-bit pick: a short path)
        wire from_write = (w_quad == c_quad) && w_depth_enable[l];
        wire from_last  = (last_write_quad == c_quad) && last_depth_written[l];
        wire from_last2 = (last2_write_quad == c_quad) && last2_depth_written[l];
        wire closer_than_write  = c_z[l * 32 +: 32] > w_depth[l * 32 +: 32];
        wire closer_than_last   = c_z[l * 32 +: 32] > last_depth[l * 32 +: 32];
        wire closer_than_last2  = c_z[l * 32 +: 32] > last2_depth[l * 32 +: 32];
        wire closer_than_memory = c_z[l * 32 +: 32] > c_memory[l * 32 +: 32];
        wire closer = from_write ? closer_than_write : from_last ? closer_than_last :
                      from_last2 ? closer_than_last2 : closer_than_memory;

        assign pass[l] = c_inside[l] && (!c_depth_test || closer);
    end
endgenerate

//==================================================================================================================
//  Step 4: WRITE (everything decided last clock, straight from registers into the tile memory)
//==================================================================================================================
always @(posedge clk) begin
    w_valid <= reset ? 1'b0 : c_valid;
    w_quad <= c_quad;
    w_colour_enable <= (!reset && c_valid && c_colour_write) ? pass : {SLOTS{1'b0}};
    w_depth_enable  <= (!reset && c_valid && c_depth_write)  ? pass : {SLOTS{1'b0}};
    w_colour <= c_colour;
    w_depth <= c_z;
    w_depth_test <= c_depth_test;
    //what lands in memory on this tick, and the tick before (for forwarding)
    last_write_quad <= w_quad;
    last_depth_written <= reset ? {SLOTS{1'b0}} : w_depth_enable;
    last_depth <= w_depth;
    last2_write_quad <= last_write_quad;
    last2_depth_written <= reset ? {SLOTS{1'b0}} : last_depth_written;
    last2_depth <= last_depth;
end

assign draw_write_quad = w_quad;
assign depth_write_enable = w_depth_enable;
assign draw_write_depth = w_depth;

//==================================================================================================================
//  THE FAR BOUNDS (coarse depth, B; 2026-11-21): for every quad of the tile, a number at or below its 8 depths
//==================================================================================================================
//A quad's FAR BOUND: 16 bits, at or below the top 16 bits of each of its 8 stored depths (bigger = closer: nothing in
//the quad is farther than it). Kept up to date from the depth writes (WRITE's registers), a few clocks after them:
//   - a write of ALL 8 depths: the bound = the smallest of the 8 new depths (exact, with or without the depth test)
//   - a write of SOME depths with the depth test: no change (with the test, depths only get closer: it still holds)
//   - a write of SOME depths WITHOUT the depth test: 0 ("nothing known": they may be farther now)
//A new tile starts with every depth 0, so every bound 0: a VALID bit per group (4 quads) is cleared at the swap, and a
//group's first write of the tile puts 0 into its other 3 quads. A write still on its way at the swap is the old
//tile's: it is dropped.
//THE STORE (2026-11-21, final: BLOCK RAM IN TWO PARTS; no block RAM answer goes into logic on its own clock: build
//FIN_r2rep's worst paths were a block RAM read straight into the smallest-of-4, 16.1 ns, and w_depth straight into
//the smallest-of-4 of the new depths, 15.9 ns):
//   QUAD BOUNDS: 4 memories (one per qx[1:0]) of 128 places ({qy[3:0], qx[4:2]}): each quad's own bound. Written at U2;
//      on the same clock the same place is read (the group's other 3 quads' bounds).
//   GROUP BOUNDS: 8 memories (one per group column qx[4:2]) of 16 places (qy[3:0]): the smallest of the group's 4
//      quad bounds, written at U5. The walker reads its row of all 8 every clock.
//THE UPDATE: U1 the new depths' smallest in pairs; the siblings read | U2 the new quad bound; written; the answers
//   (forwarded) | U3 registered | U4 waiting | U5 the group's smallest of 4 | written at U5's end.
//   (A group written for the first time this tile: its siblings are 0 (written 0), so its bound is 0.)
//THE WALKER'S SIDE: clock a: place qy | a + 1: the 8 answers registered (with "valid" and "the trap") | a + 2: each
//   compared with the depth reach zg_now, registered (hidden_g) | a + 3: the group after the walker's: hidden_g[G + 1].
//   So the reach must cover TWO moves (card prep's M: + 2 x max(0, 8 za)), and B is not used for the moves from a
//   row's first 3 places (the row must stay the same from a to a + 3).
//THE SAME-PLACE TRAP (tile_bank.v: on the chip, a block RAM read of the place being written on the same clock gives
//junk): the walker's read is marked and that group is not hidden; on the update side the quad's own bank is junk and
//is never used (its new bound is).
//A bound a few clocks old is SAFE: bounds only grow while the depth test is on, and a triangle without it stops B for
//the rest of the tile ("lowered").
function [15:0] smaller(input [15:0] x, input [15:0] y);
    smaller = (x < y) ? x : y;
endfunction
function [15:0] smallest4(input [63:0] four);            //(4 bounds, 16 bits each)
    smallest4 = smaller(smaller(four[15:0], four[31:16]), smaller(four[47:32], four[63:48]));
endfunction
function [15:0] top16(input [SLOTS*32-1:0] depths, input integer t);    //slot t's top 16 bits
    top16 = depths[t * 32 + 16 +: 16];
endfunction

//----- U1: what kind of write; the new depths' smallest in pairs -----
//(FIN3: the smallest of 4 in one clock was too slow even from registers: one compare level a clock now. U0 the pairs,
// U1 the halves, U2 the bound)
reg u0_valid = 1'b0, u0_full;
reg [9:0] u0_quad;
reg [63:0] u0_pairs;                         //slots 0 - 1, 2 - 3, 4 - 5, 6 - 7
always @(posedge clk) begin
    u0_valid <= !reset && !swap && (w_depth_enable != {SLOTS{1'b0}}) && ((&w_depth_enable) || !w_depth_test);
    u0_full <= &w_depth_enable;
    u0_quad <= w_quad;
    u0_pairs <= {smaller(top16(w_depth, 6), top16(w_depth, 7)), smaller(top16(w_depth, 4), top16(w_depth, 5)),
                 smaller(top16(w_depth, 2), top16(w_depth, 3)), smaller(top16(w_depth, 0), top16(w_depth, 1))};
end
reg u1_valid = 1'b0, u1_full;
reg [9:0] u1_quad;
reg [31:0] u1_halves;                        //slots 0 - 3, 4 - 7
always @(posedge clk) begin
    u1_valid <= !reset && !swap && u0_valid;
    u1_full <= u0_full;
    u1_quad <= u0_quad;
    u1_halves <= {smaller(u0_pairs[48 +: 16], u0_pairs[32 +: 16]), smaller(u0_pairs[16 +: 16], u0_pairs[0 +: 16])};
end
//----- U2: the quad's new bound (all 8 written: their smallest; some without the depth test: 0); written -----
reg u2_valid = 1'b0;
reg [9:0] u2_quad;
reg [15:0] u2_bound;
always @(posedge clk) begin
    u2_valid <= !reset && !swap && u1_valid;
    u2_quad <= u1_quad;
    u2_bound <= u1_full ? smaller(u1_halves[31:16], u1_halves[15:0]) : 16'd0;
end
wire u2_write = u2_valid && !swap;
wire [6:0] u2_place = {u2_quad[8:5], u2_quad[4:2]};      //quad = {qy, qx}: {its row, its group}
wire [1:0] u2_bank = u2_quad[1:0];
reg [127:0] group_seen = 128'd0;             //the groups with a quad bound written this tile (place p at [p])
wire u2_new = !group_seen[u2_place];         //the group's first: its other 3 quads get 0
always @(posedge clk) begin
    if (reset || swap) group_seen <= 128'd0;
    else if (u2_write) group_seen <= group_seen | (128'd1 << u2_place);
end
//THE SIBLINGS ARE READ A CLOCK EARLIER, AT U1 (2026-11-21, FIN2_r2rep: read and write at one place on one clock made
//Gowin build a single-port block RAM in read-before-write mode, which its place and route doesn't take: PA2122). Now
//the read place is U1's and the write place U2's: a simple dual-port block RAM. The read misses only the write landing
//on its own clock edge: the update one ahead (in U3 while this one is in U2). If that was the same group, its numbers
//are taken from U3's registers instead (FORWARDING): its own bank's new bound, and 0 in the others if it was the group's
//first write (it wrote 0 there). (That read may be the trap's junk: it is never used.)
wire [6:0] u1_place = {u1_quad[8:5], u1_quad[4:2]};
wire [63:0] answers;                         //U2: the quad bounds memories' answers for U1's place (bank b at [b x 16])
genvar qb;
generate for (qb = 0; qb < 4; qb = qb + 1) begin : quad_bank
    (* syn_ramstyle = "block_ram" *) reg [15:0] bound [0:127];
    reg [15:0] answer;
    wire write_here = u2_write && ((u2_bank == qb) || u2_new);
    always @(posedge clk) begin
        if (write_here) bound[u2_place] <= (u2_bank == qb) ? u2_bound : 16'd0;
        answer <= bound[u1_place];
`ifdef COLLISION_JUNK
        if (write_here && (u2_place == u1_place)) answer <= $random;     //(as the chip may: junk; forwarded over)
`endif
    end
    assign answers[qb * 16 +: 16] = answer;
end endgenerate
//----- U3 (the answers come), U4 (they are registered), U5 (the group's smallest of 4) -----
reg u3_valid = 1'b0, u3_new;
reg [9:0] u3_quad;
reg [15:0] u3_bound;
//(harden B, 2026-12-03) U3 holds the 4 bounds with the quad's own new one already in its bank (with_own is done on
//the way IN to U3, from U2's numbers): U4's compares start straight from registers. Before, with_own's choice and
//the two compares were in one clock: 14 logic levels (u3_quad -> u4_halves, a top path in H4_r2 and H4_r0).
//The same numbers on the same clocks as before.
reg [63:0] u3_mine;                          //the answers, the update one ahead forwarded over them, own bank = own bound
//U2: the update one ahead (in U3 now) wrote this group on the edge the answers were read
wire forward = u3_valid && ({u3_quad[8:5], u3_quad[4:2]} == u2_place);
//(everything it looks at goes in as an input: a function's other signals don't wake a simulator's continuous assign)
function [15:0] forwarded(input [15:0] answer, input [1:0] bank, input fwd, input [1:0] fwd_bank, input [15:0] fwd_bound,
                          input fwd_new);
    forwarded = !fwd ? answer : (fwd_bank == bank) ? fwd_bound : fwd_new ? 16'd0 : answer;
endfunction
wire [63:0] siblings = {forwarded(answers[48 +: 16], 2'd3, forward, u3_quad[1:0], u3_bound, u3_new),
                        forwarded(answers[32 +: 16], 2'd2, forward, u3_quad[1:0], u3_bound, u3_new),
                        forwarded(answers[16 +: 16], 2'd1, forward, u3_quad[1:0], u3_bound, u3_new),
                        forwarded(answers[0 +: 16], 2'd0, forward, u3_quad[1:0], u3_bound, u3_new)};
reg u4_valid = 1'b0, u4_new;
reg [9:0] u4_quad;
reg [15:0] u4_bound;
reg [31:0] u4_halves;                        //(FIN3: the group's smallest of 4 in two clocks) U4: the halves
reg u5_valid = 1'b0;
reg [2:0] u5_group;
reg [3:0] u5_row;
reg [15:0] u5_bound;
//the 4 quads' bounds with the quad's own new one in its own bank (that bank's answer was the trap's junk)
function [63:0] with_own(input [63:0] four, input [1:0] bank, input [15:0] own);
    with_own = {(bank == 2'd3) ? own : four[48 +: 16], (bank == 2'd2) ? own : four[32 +: 16],
                (bank == 2'd1) ? own : four[16 +: 16], (bank == 2'd0) ? own : four[0 +: 16]};
endfunction
always @(posedge clk) begin
    u3_valid <= !reset && !swap && u2_write;
    u3_new <= u2_new;  u3_quad <= u2_quad;  u3_bound <= u2_bound;
    u3_mine <= with_own(siblings, u2_quad[1:0], u2_bound);
    u4_valid <= !reset && !swap && u3_valid;
    u4_new <= u3_new;  u4_quad <= u3_quad;  u4_bound <= u3_bound;
    u4_halves <= {smaller(u3_mine[48 +: 16], u3_mine[32 +: 16]), smaller(u3_mine[16 +: 16], u3_mine[0 +: 16])};
    u5_valid <= !reset && !swap && u4_valid;
    u5_group <= u4_quad[4:2];
    u5_row <= u4_quad[8:5];
    u5_bound <= u4_new ? 16'd0 : smaller(u4_halves[31:16], u4_halves[15:0]);
end
wire u5_write = u5_valid && !swap;

//----- THE WALKER'S SIDE: the 8 groups of its row -----
wire [7:0] hidden_g;                         //a + 3: group g (of the walker's row, read at a) is behind the depth reach
genvar gc;
generate for (gc = 0; gc < 8; gc = gc + 1) begin : group_bank
    (* syn_ramstyle = "block_ram" *) reg [15:0] bound [0:15];
    reg [15:0] answer;
    reg [15:0] valid = 16'd0;                //the rows whose group bound was written this tile
    wire write_here = u5_write && (u5_group == gc);
    always @(posedge clk) begin
        if (write_here) bound[u5_row] <= u5_bound;
        answer <= bound[qy[3:0]];
`ifdef COLLISION_JUNK
        if (write_here && (u5_row == qy[3:0])) answer <= $random;     //(as the chip may: junk)
`endif
        if (reset || swap) valid <= 16'd0;
        else if (write_here) valid <= valid | (16'd1 << u5_row);
    end
    reg ok_1 = 1'b0, ok_2 = 1'b0;            //a + 1, a + 2: written this tile, and not the trap
    reg [15:0] bound_2 = 16'd0;              //a + 2: the answer, registered
    reg hidden_3 = 1'b0;                     //a + 3
    always @(posedge clk) begin
        ok_1 <= valid[qy[3:0]] && !(write_here && (u5_row == qy[3:0]));
        ok_2 <= ok_1;
        bound_2 <= answer;
        hidden_3 <= ok_2 && (zg_now[31:16] < bound_2);
    end
    assign hidden_g[gc] = hidden_3;
end endgenerate
//the group after the walker's (none after group 7)
wire [2:0] group_after = qx[4:2] + 3'd1;
assign hidden_ahead = (qx[4:2] != 3'd7) && hidden_g[group_after];

//==================================================================================================================
//  THE COLOUR LANE (smooth shading, 2026-11-12; step 4b: the delay)
//==================================================================================================================
//Every quad's colour write leaves COLOUR_DELAY ticks after its depth write, through the colour banks' own write address
//(colour_write_quad). A smooth triangle's colours need that long (one 1 / q per quad: the reciprocal unit and the
//multiplies, step 4c); flat ones go the same way so all colours land in order. The depth test and its forwarding are
//untouched (depths are still written at WRITE). The depth test's "drawn?" mask (w_colour_enable) rides along.
//Plain vectors shifted along one station a tick (not register lists: Gowin has merged lists into RAMs); only the
//enables are reset (a reset on every bit made one signal drive thousands of registers).
localparam COLOUR_DELAY = 15;                //(the lane below: E18 is its last station, WRITE is E3)
//2026-11-17 (the chip was too full to route: fewer flip-flops, the same numbers on the same clocks): the line was
//15 rows of registers (8 mask bits + 10 quad bits each = 270 flip-flops). Now:
//   cl_valid   one bit per row, in registers WITH the reset: "this row's mask is not all 0". It is what "busy" looks
//              at (lane_busy below), and it gates the last row, so nothing unknown can ever come out.
//   the masks  the first 14 rows wait in a LUT memory (delay_lut.v; a memory has no reset and holds anything at
//              power-on); the 15th row (cl_enable_last) is a register as before, loaded only when its valid bit is
//              1, else 0: exactly what the old line's last row held (a row with valid = 0 was all 0).
//   the quads  never reset before either: all 15 rows in a LUT memory.
reg [COLOUR_DELAY-1:0] cl_valid;             //row d's at [d]: row 0 = the newest
wire [SLOTS-1:0] cl_enable_13;               //the mask that went in 14 ticks ago (row 13 of the old line)
reg [SLOTS-1:0] cl_enable_last;              //row 14: what is written
delay_lut #(.WIDTH(SLOTS), .DELAY(COLOUR_DELAY - 1), .START(0)) cl_enable_wait (.clk(clk), .advance(1'b1), .in(w_colour_enable), .out(cl_enable_13));
delay_lut #(.WIDTH(10), .DELAY(COLOUR_DELAY), .START(1)) cl_quad_wait (.clk(clk), .advance(1'b1), .in(w_quad), .out(colour_write_quad));
always @(posedge clk) begin
    cl_valid <= reset ? {COLOUR_DELAY{1'b0}} : {cl_valid[COLOUR_DELAY-2:0], (w_colour_enable != 0)};
    cl_enable_last <= (reset || !cl_valid[COLOUR_DELAY-2]) ? {SLOTS{1'b0}} : cl_enable_13;
end
assign colour_write_enable = cl_enable_last;
//==================================================================================================================
//  THE COLOUR LANE (smooth shading, 2026-11-12; step 4c: the colours worked out)
//==================================================================================================================
//A smooth triangle's colour changes across it: for each channel h the walker also steps a plane P = colour x q / 512
//(q = depth), and colour = P x 512 / q, worked out per pixel with ONE 1 / q per quad (q at the quad's centre). Every
//quad goes through the lane (a flat one carries its one colour), so all colours land in order. Tick by tick, for a
//quad the walker is at (E1 = the tick edge the test registers take it):
//   E1  LANE 0   each pixel's P at its centre (the walker's P + 0, A, B or A + B), q at the quad's centre
//   E2  PICK     the values are taken WHERE THE TRIANGLE IS (2026-11-16, below) -> the reciprocal
//   E3 - E13     the reciprocal works (11 stations). MEANWHILE (2026-11-16: the scaling needs only p, the place of
//                q's highest 1 bit, not the reciprocal's answer: p is found here, beside the lane, at once):
//     E3  SCALE 1  which way and how far to shift (P x 2^(25 - p))
//     E4  SCALE 2  the shift (27 bits kept) and "too big"
//     E5  SCALE 3  the clamp
//     E6 - E13     the scaled P values (27 bits) wait for r: 8 rows (was: 32-bit values waiting 11 rows)
//   E14 TIMES    x r (17 bits), the tick r leaves the reciprocal: one DSP block each, 16 of them
//   E15 ROUND    / 2^32, rounded, clamped to 0 .. 255
//   E16 - E18    FOG (fog.v's DIFF, TIMES and ADD; its amount was worked out from q in E3 - E6 and waited alongside)
//The depth test's mask reaches the end of the delay line above (COLOUR_DELAY = 15 after WRITE, E3) at E18 too, so the
//colour and its mask are written together. Plain vectors throughout: pixel i, channel h at [(i x 4 + h) x W].
//
//PICK (E2): WHY. With 2x anti-aliasing a pixel is drawn when either of its 2 sample points is inside the triangle,
//so its CENTRE can be just outside (and so can the quad's centre). On a face seen almost edge-on, P and q change
//enormously within a fraction of a pixel: a value taken at a centre outside the triangle is far out of range, and
//the colour ran to 255 (white pixels on the cube's edge in the lamps demo, frames 38 and 52: the user saw them).
//Inside the triangle a plane is always between its 3 corner values. So:
//   q   both middle sample points inside (pixel 0's sample 1 and pixel 3's sample 0: the quad's centre is half way
//       between them, so it is inside): the centre's q, as before. Otherwise q at the quad's first inside sample
//       (the very number the depth test used for that slot).
//   P   a pixel with both samples inside (its centre is half way between them): the centre's P, as before. Only
//       sample 0 inside: P a quarter pixel up and left (- (A + B) / 4). Only sample 1: a quarter down and right.
//Every pixel whose centre is inside gets exactly what it got before; only the others change.
localparam LANE_RECIP = 11;
localparam NP = 4;                           //the 4 channels. 2026-11-17: ONE COLOUR PER QUAD (were 4 pixels x 4
                                             //channels = 16 lanes): worked out where q is taken (the quad's centre
                                             //when it is inside, else the quad's first inside sample point)
//half a pixel's depth change right and down, on their own: signed, so >>> keeps the sign (inside a sum with the
//unsigned z_now, >>> would shift a negative step as if it were a huge positive number: main's 379c586 fix)
wire signed [31:0] half_za = step_za >>> 1;
wire signed [31:0] half_zb = step_zb >>> 1;

//----- LANE 0 (E1) -----
//(2026-11-17: the triangle's flat colour and its "smooth" bit used to ride through every station here, E1 .. E14:
// 33 bits x 14 rows of registers that nothing looked at on the way. They wait in ONE LUT memory now, from the walker
// straight to TIMES: see "flat_wait" there)
reg [16*32-1:0] ln_p;                        //each pixel's centre: pixel i, channel h at [(i x 4 + h) x 32]
reg ln_fogged;
reg [31:0] ln_q;
reg [127:0] ln_quarter;                      //each channel's (A + B) / 4: a quarter pixel right and down
reg [127:0] ln_half;                         //each channel's (A + B) / 2: from pixel 0's centre to the quad's centre
integer li, lh;
always @(posedge clk) begin
    for (li = 0; li < 4; li = li + 1)
        for (lh = 0; lh < 4; lh = lh + 1)
            ln_p[(li * 4 + lh) * 32 +: 32] <= cp_now[lh * 32 +: 32]
                                             + ((li % 2) ? step_ca[lh * 32 +: 32] : 32'd0)
                                             + ((li / 2) ? step_cb[lh * 32 +: 32] : 32'd0);
    ln_fogged <= tri_fogged;
    ln_q <= z_now + half_za + half_zb;                      //the quad's centre: half a pixel right and down
    for (lh = 0; lh < 4; lh = lh + 1)
        ln_quarter[lh * 32 +: 32] <= quarter_of(step_ca[lh * 32 +: 32], step_cb[lh * 32 +: 32]);
    for (lh = 0; lh < 4; lh = lh + 1)
        ln_half[lh * 32 +: 32] <= half_of(step_ca[lh * 32 +: 32], step_cb[lh * 32 +: 32]);
end
function [31:0] half_of(input signed [31:0] right, input signed [31:0] down);
    reg signed [32:0] both;
    begin
        both = right + down;
        half_of = both >>> 1;
    end
endfunction
function [31:0] quarter_of(input signed [31:0] right, input signed [31:0] down);
    reg signed [32:0] both;
    begin
        both = right + down;
        quarter_of = both >>> 2;             //(rounded down; 32 bits kept: P wraps at 32 bits like its steps)
    end
endfunction

//----- PICK (E2): the values where the triangle is. test_inside: the edge tests of the 8 slots, caught at E1;
//      test_z: each slot's own depth, caught at E1 (slot = pixel x 2 + sample) -----
//(quad_pick, centre_inside and the per-channel pick copies are registers loaded beside test_inside: see there)
reg [NP*32-1:0] lk_p;                        //the quad's one P per channel, at the place q is taken
reg lk_fogged;
reg [31:0] lk_q;
always @(posedge clk) begin
    //the centre inside: pixel 0's centre + (A + B) / 2 = the quad's centre. Otherwise the first inside slot's own
    //sample point: its pixel's centre - (A + B) / 4 (sample 0) or + (A + B) / 4 (sample 1)
    for (lh = 0; lh < 4; lh = lh + 1)
        lk_p[lh * 32 +: 32] <= pick_add_c[lh] ? ln_p[(pick_pixel_c[lh * 2 +: 2] * 4 + lh) * 32 +: 32] + (pick_centre_c[lh] ? ln_half[lh * 32 +: 32] : ln_quarter[lh * 32 +: 32])
                                              : ln_p[(pick_pixel_c[lh * 2 +: 2] * 4 + lh) * 32 +: 32] - ln_quarter[lh * 32 +: 32];
    lk_q <= centre_inside ? ln_q : test_z[quad_pick * 32 +: 32];
    lk_fogged <= ln_fogged;
end

//----- p: where q's highest 1 bit is (q is between 2^p and 2^(p + 1)). The reciprocal finds the same number in
//      its own first station; found here too, so the scaling doesn't have to wait 11 stations for it -----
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
function [5:0] highest_one(input [31:0] number);
    highest_one = top_one({32'd0, number});
endfunction
wire [5:0] lk_exp = highest_one((lk_q == 32'd0) ? 32'd1 : lk_q);

wire [35:0] lane_r;
wire [5:0] lane_p;
reciprocal lane_recip (.clk(clk), .advance(1'b1), .area({4'd0, (lk_q == 32'd0) ? 32'd1 : lk_q}), .r(lane_r), .p(lane_p));

//----- SCALE (E3 - E5, while the reciprocal works): P x 2^(25 - p), kept NARROW (27 bits: main's f24d140, after a 64-bit version knotted the
//router), in 3 clocks: which way and how far; the shift; the clamp. Whether a result fits in 27 bits comes from how many
//of P's top bits just repeat its sign (n): P needs 32 - n bits, so P x 2^a needs 32 - n + a, P / 2^b needs 32 - n - b.
//(2026-12-05, fix U) with the tree top_one instead of a loop that counts (a chain of 10 - 11 steps in the synthesized
//design, tools/logic_depth.py): the bits that DIFFER from the sign are x = v[30:0] turned over by the sign; with a 1
//put below them, the highest 1 is at place h + 1 (h = x's highest 1) or at 0 (no bit differs), and the count is
//31 - that place = that place with its 5 bits turned over. The same number: test/redundant_signs_equal_tb.v.
function [4:0] redundant_signs(input [31:0] v);      //how many of bits 30, 29 ... equal bit 31, from the top
    reg [30:0] differs;
    reg [5:0] place;
    begin
        differs = v[30:0] ^ {31{v[31]}};
        place = top_one({32'd0, differs, 1'b1});
        redundant_signs = ~place[4:0];
    end
endfunction
//bits 32 .. 6 of (P, sign bit repeated above it) moved left by 0 .. 31
function [26:0] moved_left(input [31:0] value, input [4:0] by);
    reg [62:0] wide;
    begin
        wide = {{31{value[31]}}, value} << by;
        moved_left = wide[32:6];
    end
endfunction
//SC1 (E3): which way and how far (one copy per lane: one copy drove every lane's shifter, main's timing fix)
(* syn_preserve = 1 *) reg [NP-1:0] s1_left;
(* syn_preserve = 1 *) reg [NP*6-1:0] s1_amount;
(* syn_preserve = 1 *) reg [NP*5-1:0] s1_shift;       //31 - p: how far left (see SC2)
reg [NP*32-1:0] s1_p;
reg [NP*5-1:0] s1_n;
always @(posedge clk) begin
    for (li = 0; li < NP; li = li + 1) begin
        s1_left[li] <= (lk_exp <= 6'd25);
        s1_amount[li * 6 +: 6] <= (lk_exp <= 6'd25) ? (6'd25 - lk_exp) : (lk_exp - 6'd25);
        s1_n[li * 5 +: 5] <= redundant_signs(lk_p[li * 32 +: 32]);
        s1_shift[li * 5 +: 5] <= 5'd31 - lk_exp[4:0];
    end
    s1_p <= lk_p;
end
//SC2 (E4): the shift (27 bits kept; P is signed: a pixel centre just outside the triangle can give a slightly negative
//P) and "too big" (left by a: needs n >= 5 + a; right by b: needs n + b >= 5)
reg [NP*27-1:0] s2_v;
reg [NP-1:0] s2_over, s2_negative;
always @(posedge clk) begin
    for (li = 0; li < NP; li = li + 1) begin
        //(two separate statements: mixed into one "? :" with the unsigned left shift, >>> would turn into a plain
        //shift with no sign copies: the signed / unsigned trap)
        //(2026-11-17: ONE shifter instead of a left one, a right one and a pick between them. P x 2^(25 - p) =
        // (P moved LEFT by 31 - p) / 64: left by 25 - p when p <= 25 (the 6 bits dropped at the bottom are
        // zeros), right by p - 25 when p > 25 (moving left first and dropping 6 keeps exactly the bits a right
        // shift keeps). P goes in with its sign bit repeated above it, so a right shift copies the sign. The
        // same 27 bits as before for every P and p: raster_tb.)
        s2_v[li * 27 +: 27] <= moved_left(s1_p[li * 32 +: 32], s1_shift[li * 5 +: 5]);
        s2_over[li] <= s1_left[li] ? ({1'b0, s1_n[li * 5 +: 5]} < 6'd5 + s1_amount[li * 6 +: 6])
                                   : ({2'b00, s1_n[li * 5 +: 5]} + {1'b0, s1_amount[li * 6 +: 6]} < 7'd5);
        s2_negative[li] <= s1_p[li * 32 + 31];
    end
end
//SC3 (E5): the clamp (a real pixel's P / q is under 2: this fits; a value outside the triangle is clamped, never drawn)
reg [NP*27-1:0] sc_p;
always @(posedge clk) begin
    for (li = 0; li < NP; li = li + 1)
        sc_p[li * 27 +: 27] <= !s2_over[li] ? s2_v[li * 27 +: 27] : s2_negative[li] ? 27'h4000000 : 27'h3FFFFFF;
end

//----- E6 - E13: the scaled values wait for the reciprocal's answer (8 ticks: the reciprocal's 11 stations less
//      the 3 the scaling took) -----
//2026-11-17 (the chip was too full to route): this was 8 rows of plain registers = 8 x 432 = 3,456 flip-flops that
//only carried the numbers along. Now a LUT memory (delay_lut.v: in on a tick, out 8 ticks later = the old last row
//on the same clock): 432 output flip-flops + 108 memory cells. Nothing here was ever reset, and nothing read a row
//on the way. (The flat colour and "smooth" that waited beside them: "flat_wait" at TIMES below.)
localparam SCALED_WAIT = LANE_RECIP - 3;
wire [NP*27-1:0] sw_p_out;
delay_lut #(.WIDTH(NP*27), .DELAY(SCALED_WAIT), .START(2)) scaled_wait (.clk(clk), .advance(1'b1), .in(sc_p), .out(sw_p_out));
wire [16:0] lane_r17 = lane_r[35:19];        //the reciprocal's answer, 17 bits of it, straight from its last register

//----- TIMES (E14): P' x r (27 x 18 bits signed: one DSP block each) -----
reg [NP*45-1:0] tm_v;
always @(posedge clk) begin
    for (li = 0; li < NP; li = li + 1)
        tm_v[li * 45 +: 45] <= $signed(sw_p_out[li * 27 +: 27]) * $signed({1'b0, lane_r17});
end
//2026-11-17: the triangle's flat colour and "smooth" bit at E14. They used to be copied station to station (LANE 0,
//PICK, SCALE 1 - 3, the 8 waiting rows, TIMES: 14 rows x 33 bits = 462 flip-flops). The walker's own registers
//(tri_colour, tri_smooth) are what LANE 0 took at E1, so one LUT memory of 14 ticks from them gives the same numbers
//on the same clock: 33 output flip-flops (they ARE the old tm_smooth and tm_colour) + 9 memory cells.
localparam FLAT_WAIT = LANE_RECIP + 3;       //E1 .. E14: LANE 0, PICK, 3 of scaling, 8 of waiting, TIMES
wire tm_smooth;
wire [31:0] tm_colour;
wire tm_textured;                           //(2026-11-18: "this quad's triangle has a texture" waits with them: for the fog's split)
wire [1:0] tm_blend;                        //(2026-11-19: the triangle's blend mode waits with them, then 10 ticks more: below)
delay_lut #(.WIDTH(36), .DELAY(FLAT_WAIT), .START(3)) flat_wait (.clk(clk), .advance(1'b1), .in({tri_blend, tri_textured, tri_smooth, tri_colour}), .out({tm_blend, tm_textured, tm_smooth, tm_colour}));
//THE BLEND MODE (2026-11-19) from E14 to the texture outputs at E24, beside the colour (ROUND, the fog's 3 stations
//and the 6 ticks of "colours_wait" below: 10 ticks). Nothing looks at it on the way.
delay_lut #(.WIDTH(2), .DELAY(10), .START(7)) blend_wait (.clk(clk), .advance(1'b1), .in(tm_blend), .out(tex_blend));

//----- ROUND (E15): / 2^32, rounded, clamped to 0 .. 255; each pixel's colour (or the one flat colour) -----
//(colour = P x 512 / q = P' x 2^(p - 25) x 512 x r' x 2^19 / 2^(35 + p) = P' x r' / 2^32)
function [7:0] channel_of(input signed [44:0] v);
    reg signed [44:0] w;
    begin
        w = (v + 45'sd2147483648) >>> 32;                         //(+ 2^31: rounds to the nearest)
        channel_of = (w < 0) ? 8'd0 : (w > 45'sd255) ? 8'd255 : w[7:0];
    end
endfunction
reg [31:0] rd_pixel;                         //the quad's colour
reg rd_textured;                             //(2026-11-18) beside it: its triangle has a texture
always @(posedge clk) rd_textured <= tm_textured;
always @(posedge clk)
    rd_pixel <= tm_smooth ? {channel_of(tm_v[3 * 45 +: 45]), channel_of(tm_v[2 * 45 +: 45]),
                             channel_of(tm_v[1 * 45 +: 45]), channel_of(tm_v[0 * 45 +: 45])}
                          : tm_colour;

//----- FOG (E16 - E18): each pixel's colour toward the fog colour, by how far the quad is (fog.v) -----
//q goes in from PICK (lk_q, its amount ready at E6); the colours from ROUND 9 clocks later
wire [31:0] fg_pixel;
//(2026-11-18, the fog after the texture: for a textured quad the fog unit only makes the colour dimmer and hands the
// fog's own part and a grey beside it: fog.v, THE SPLIT. They go to the texture path with the colour.)
wire [23:0] fg_term;
wire [7:0] fg_grey;
fog #(.WAIT(9), .PIXELS(1)) fog_unit (
    .clk(clk), .q_in(lk_q), .fogged_in(lk_fogged), .pixels_in(rd_pixel), .pixels_out(fg_pixel),
    .split_in(rd_textured), .term_out(fg_term), .grey_out(fg_grey),
    .fog_colour(fog_colour), .table_write(fog_table_write), .table_row(fog_table_row), .table_word(fog_table_word)
);

//slot t (pixel t / SPP's sample t % SPP) gets that pixel's colour
localparam SPP = SLOTS / 4;
genvar cs;
generate
    for (cs = 0; cs < SLOTS; cs = cs + 1) begin : colour_slot
        assign draw_write_colour[cs * 32 +: 32] = fg_pixel;
    end
endgenerate

//Busy while any colour is still in the lane, from a register (an OR of 112 bits; 15 since 2026-11-17): loaded with "is the line's NEXT
//content non-empty?" (the same shift as above), so lane_busy = "the line holds a colour" on every tick, exactly: no
//tick early (a register of the line's CURRENT content would say "empty" for the tick a colour has just entered)
reg lane_busy;
reg tex_busy;                        //the same for the 6 ticks from the colour write to the texture outputs (below)
//(2026-11-17: the line's rows are in a memory now; cl_valid has one bit per row = "this row's mask is not 0", so
// the same question is asked of 15 bits)
always @(posedge clk) lane_busy <= reset ? 1'b0 : ({cl_valid[COLOUR_DELAY-2:0], (w_colour_enable != 0)} != 0);

assign busy = walking || test_valid || c_valid || w_valid || lane_busy || tex_busy;

//==================================================================================================================
//  THE TEXTURE LANE (textures step 5, 2026-11-16): each quad's place in its texture
//==================================================================================================================
//Beside the colour lane, tick for tick:
//   E1         LANE 0: the U and V planes at each of the quad's 8 sample points
//   E2         the first sample point that is INSIDE the triangle is picked; its U and V go on
//   E2 - E13   they wait for the reciprocal (the colour lane's own 1 / q: at the quad's centre, or at its first
//              inside sample when the centre is outside the triangle: see PICK above)
//   E14 - E24  texture_coords.v: the 4 pixels' u, v and the mipmap level (its 11 stations)
//The answers leave at E24, six ticks after the quad's colour write (E18): tex_drawn and tex_quad are that write's
//mask and quad, six ticks later. (The texture unit, step 7, will line the two lanes up again.)
//
//WHY A SAMPLE POINT INSIDE THE TRIANGLE: the card's U and V are 27-bit numbers that wrap around past their field's
//ends. Between the triangle's 3 corners they always fit (setup sees to that, with 4,096 of room for rounding), but
//the quad's centre can lie OUTSIDE the triangle at its tips, and there a plane's value can be past the end: it would
//wrap to the other end = a texel from the far side of the texture on a corner pixel. A sample point that passed the
//3 edge tests is inside, so its value is always right; texture_coords steps from there to the centre after its
//multiply, where there is room.
//
//THE TEXTURE LIST: a triangle's own numbers (its 4 plane steps, q's 2 steps, shift, "too steep", slot: 186 bits) are
//needed 12 ticks after the walker has left a quad, and by then the walker may be several triangles further on (a
//small triangle takes one tick). So they don't ride with every quad: each triangle's numbers are written ONCE into a
//16-place list when it is taken, and each quad carries only its triangle's place number (4 bits). 16 places are
//enough: at most 13 triangles can be between LANE 0 and the list's reader (one is taken a tick at the most).
(* syn_ramstyle = "distributed_ram" *) reg [185:0] texture_list [0:15];
always @(posedge clk)
    if (take_c[7])                       //(copy 7 of "take": see THE WALKER'S REGISTERS)
        texture_list[tri_number + 4'd1] <= {texture_slot, texture_steep, texture_shift, zb, za, tex_vb, tex_va, tex_ub, tex_ua};

//----- LANE 0 (E1): the planes at the quad's 8 sample points (slot t = pixel x 2 + sample) -----
//From the walker's pixel (the quad's top-left pixel centre): + A for a right pixel, + B for a bottom one, then a
//quarter pixel up-left (sample 0: - (A + B) / 4) or down-right (sample 1: + (A + B) / 4). 27 bits, wrapping.
//(the card's values are + 2^26, to keep them positive through setup: taken off here = the top bit turned over)
//(2026-11-21 final: A + B, q = (A + B) / 4 rounded down and -q come ready-made from card prep (lane_u, lane_v): each
// sample is the quad's value + a picked pixel offset (0, A, B, A + B) + a picked q or -q: two adds of registers. The
// same 27-bit numbers as before: the offsets wrap at 27 bits like the sum. Build FIN3_r2rep: step_ub -> ln_us 16.8 ns.)
function [26:0] at_sample(input [26:0] here, input [26:0] right, input [26:0] down, input [80:0] lane, input [2:0] t);
    reg [26:0] pixel, sample, sum;
    begin
        pixel = (t[2:1] == 2'd0) ? 27'd0 : (t[2:1] == 2'd1) ? right : (t[2:1] == 2'd2) ? down : lane[26:0];
        sample = t[0] ? lane[53:27] : lane[80:54];
        sum = here + pixel + sample;
        at_sample = {!sum[26], sum[25:0]};
    end
endfunction
reg [8*27-1:0] ln_us, ln_vs;         //slot t's at [t x 27]
reg ln_textured;
reg [3:0] ln_number;
integer lt;
always @(posedge clk) begin
    for (lt = 0; lt < 8; lt = lt + 1) begin
        ln_us[lt * 27 +: 27] <= at_sample(u_now, step_ua, step_ub, lane_u, lt[2:0]);
        ln_vs[lt * 27 +: 27] <= at_sample(v_now, step_va, step_vb, lane_v, lt[2:0]);
    end
    ln_textured <= tri_textured;
    ln_number <= tri_number;
end

//----- E2: the first slot whose sample point is inside the triangle (test_inside: the edge tests, caught at E1) -----
function [2:0] first_inside(input [7:0] slots_inside);
    integer i;
    begin
        first_inside = 3'd0;                 //(nothing inside: nothing of this quad is drawn, any point will do)
        for (i = 7; i >= 0; i = i - 1)
            if (slots_inside[i]) first_inside = i;
    end
endfunction
wire [2:0] ln_pick = quad_pick;              //(the colour lane's PICK uses the same one)

//----- E2 - E13: waiting for the reciprocal (shifted along: station d at [d x W]; one more station than the colour
//      lane's wait: the colour lane's PICK station is in front of the reciprocal) -----
//2026-11-17 (the chip was too full to route): these were 12 rows of plain registers (27 + 27 + 3 + 1 + 4 = 62 bits
//a row = 744 flip-flops), read only at the last row and never reset. Now one LUT memory (delay_lut.v: in on a tick,
//out 12 ticks later = the old last row on the same clock): 62 output flip-flops + 16 memory cells.
localparam TEX_WAIT = LANE_RECIP + 1;
//(2026-11-18: "centre_inside" rides with them: texture_coords must know whether the lane's 1 / q is the quad's
// centre's or the picked sample point's: see THE ANCHOR there. It is loaded on the same clock as quad_pick.)
wire lw_centre;
wire [26:0] lw_us, lw_vs;                    //the picked sample point's U and V, 12 ticks on
wire [2:0] lw_pick;
wire lw_textured;
wire [3:0] lw_number;
delay_lut #(.WIDTH(27 + 27 + 3 + 1 + 4 + 1), .DELAY(TEX_WAIT), .START(4)) tex_wait (
    .clk(clk), .advance(1'b1),
    .in({centre_inside, ln_us[ln_pick * 27 +: 27], ln_vs[ln_pick * 27 +: 27], ln_pick, ln_textured, ln_number}),
    .out({lw_centre, lw_us, lw_vs, lw_pick, lw_textured, lw_number})
);
//the quad's triangle's numbers, from the list
wire [185:0] listed = texture_list[lw_number];

//----- E14 - E24: the 4 pixels' u, v and the level -----
texture_coords coords (
    .clk(clk),
    .us(lw_us), .vs(lw_vs), .pick(lw_pick),
    .au(listed[26:0]), .bu(listed[53:27]), .av(listed[80:54]), .bv(listed[107:81]),
    .za(listed[139:108]), .zb(listed[171:140]),
    .r(lane_r[35:19]), .p(lane_p), .centre(lw_centre),
    .s(listed[176:172]), .steep(listed[177]),
    .textured(lw_textured), .slot(listed[185:178]),
    .u(tex_pu), .v(tex_pv), .level(tex_level), .textured_out(tex_textured), .slot_out(tex_slot)
);
//the colour write's mask and quad (E18), six ticks on (5 rows here + the output registers)
//(2026-11-17: the quad number's 5 rows are in a LUT memory now (50 flip-flops -> 10 + 3 memory cells); tex_quad,
// the output register, takes the memory's answer as it took the 5th row. The mask's rows stay registers: they are
// reset, and "busy" looks at all of them.)
reg [5*SLOTS-1:0] tex_drawn_wait;
wire [9:0] tex_quad_4;                       //the colour write's quad, 5 ticks on (the old 5th row)
delay_lut #(.WIDTH(10), .DELAY(5), .START(5)) tex_quad_wait (.clk(clk), .advance(1'b1), .in(colour_write_quad), .out(tex_quad_4));
always @(posedge clk) begin
    tex_drawn_wait <= reset ? {5*SLOTS{1'b0}} : {tex_drawn_wait[4*SLOTS-1:0], colour_write_enable};
    tex_drawn <= reset ? {SLOTS{1'b0}} : tex_drawn_wait[4*SLOTS +: SLOTS];
    tex_quad <= tex_quad_4;
    //busy until the last quad has left on the texture outputs: "will the 5 rows or tex_drawn hold a quad after
    //this tick?" (as lane_busy: from the registers' NEXT content, so it is never a tick late)
    tex_busy <= reset ? 1'b0 : ({tex_drawn_wait, colour_write_enable} != 0);
end
//the quad's one colour, 6 ticks after the colour write (the same for its 4 pixels; 2026-11-17)
delay_lut #(.WIDTH(64), .DELAY(6), .START(6)) colours_wait (.clk(clk), .advance(1'b1), .in({fg_grey, fg_term, fg_pixel}), .out({tex_fog, tex_colour}));

endmodule
