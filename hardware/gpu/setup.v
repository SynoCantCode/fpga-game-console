// setup.v
// The front half's translator: takes a triangle that is already flat on the screen (3 corners, from projection)
// and turns it into its CARD: the 3 line equations of its sides, its distance plane, its box, colour and switches.
// Then it writes the card into DDR3 and tells binning "card n, with this box".
//
// THE 3 LINES. Each side is a line a.x + b.y + c = 0 (x, y in pixels). Plug a pixel in: positive = the triangle's
// side of that line. All 3 positive = inside. For the side from corner I to corner J (positions in 1/16 pixel):
//      a = (I.y - J.y) x 16          (how much the answer changes per pixel right)
//      b = (J.x - I.x) x 16          (how much it changes per pixel down)
//      c = the answer at pixel (0, 0)'s centre = (J.x - I.x)(8 - I.y) - (J.y - I.y)(8 - I.x)
//   Line k is the side OPPOSITE corner k (line 0: corner 1 -> 2, line 1: corner 2 -> 0, line 2: corner 0 -> 1).
//
// WHICH WAY ROUND (the 2D cross product of the arrows from corner 0 to corners 1 and 2):
//      area = (x1 - x0)(y2 - y0) - (y1 - y0)(x2 - x0)
//   positive: the front, keep it.  negative: the BACK: dropped if "hide back faces" is on, otherwise flipped
//   (all 3 lines turn around (x -1), lines 1 and 2 trade places).  zero: a flat sliver, dropped.
//
// THE BOX: the smallest and largest x and y of the corners, in whole pixels, cut to the screen. A triangle whose box
// misses the screen completely is dropped.
//
// THE DISTANCE PLANE: z = A.x + B.y + C through the 3 corners' distances. Line k's answer divided by the area is
// corner k's share of a pixel (1 at corner k, 0 on the far side; the 3 shares add up to 1), so
//      A = (a0.z0 + a1.z1 + a2.z2) / area,   B = (b0.z0 + b1.z1 + b2.z2) / area
//   (the same answers Cramer's rule gives). The "/ area" is done by multiplying with 1 / area from reciprocal.v.
//   C (the value at pixel (0, 0)) then comes from corner 0, which the plane goes through:
//      C = z0 - A.(x0 - 1/2 pixel) - B.(y0 - 1/2 pixel)          (pixel centres are at + 1/2)
//   (Cheaper than a third sum c0.z0 + c1.z1 + c2.z2 / area: those are the widest numbers of all. And card_prep later
//   works out C + A.x + B.y with the SAME A and B, so their rounding cancels out near the triangle.)
//   (A flipped triangle gives the same plane: its lines and its area both change sign.)
//
// AN ASSEMBLY LINE OF 23 STATIONS, HALF AS WIDE AS IT WAS (2026-11-17). Before, every station was built for a whole
// triangle every clock: 8 multiplies for the lines and the area, 6 for the plane's two sums, 8 for the two sums x
// 1 / area, 2 for the tilt, two 128-bit adders and shifters side by side. But a triangle arrives at most every 6
// clocks (on average every 40). So now the line carries ITEMS, one per clock, and each station does ONE thing per item:
//   a triangle = 2 LINES items (once per triangle), then 2 PLANE items (the A half, the B half) for each of its passes
//   LINES A:  a_k x (8 - I.x) for the 3 lines      } added up: the 3 lines' c. And c0 + c1 + c2 IS the area (the 3
//   LINES B:  b_k x (8 - I.y) for the 3 lines      } lines' answers at any point add up to it): no multiply of its own
//   PLANE A:  a_k x (the corner's value) for the 3 corners -> their sum -> x 1 / area -> A -> A x (x0 - 1/2 pixel)
//   PLANE B:  b_k x (the corner's value)                    -> ...                    -> B -> B x (y0 - 1/2 pixel), C
// The same 3 multipliers make all four kinds of products, 4 (not 8) multiply a sum with 1 / area, 1 (not 2) the tilt.
// A BACK FACE: once the LINES items have given the area's sign, the PLANE items of a triangle that is the wrong way
// round take every a and b turned around (x -1). That is the flipped triangle's lines, so they go to the card as they
// are, and the sums come out as "sum x -1", which is what dividing by the negative area needs: nothing downstream
// has to know about the sign. The PLANE items wait for that sign: 2 empty clocks after the LINES items.
//   0 OPERANDS  the 3 a's or b's (subtractions) and what they are multiplied with
//   1 PRODUCTS  the 3 multiplies
//   2 SUMS      the 3 products added (a plane's sum); LINES: each line's c collected
//   3           LINES: the area = the two LINES sums added; its sign; its size into the reciprocal
//   3 - 14      a plane's sum waits for the reciprocal (in LUT memory)
//   15 PIECES   the sum x (1 / area), in 4 pieces (each one DSP block)
//   16 PAIRS    the pieces added in pairs
//   17 JOIN     the pairs added together
//   18 SHIFT    shifted back (by 30 + p: all but the last bit of the shift)
//   19 PLANE    + 1 and the last bit dropped (that rounds to the nearest): A or B. Too steep?
//   20 TILT     A x (8 - x0) or B x (8 - y0)
//   21 SUM      8 - the A half's tilt; then - the B half's (only the bottom 36 bits are needed)
//   22 C        C = z0 - that / 16 (with the B half)
//   then the CARD: write it (2 bursts), hand number + box to binning
// What belongs to the whole triangle (its lines, box, colour, switches, keep / drop) is written ONCE into a small
// queue in block RAM ("THE TRIANGLE QUEUE") when its first PLANE items go in, and read at the card station.
// HOW LONG A TRIANGLE TAKES TO GO IN: flat 6 clocks (what projection can deliver at most), smooth 14, textured flat
// 12, textured smooth 18.
// The card layout is the one card_prep reads (see card_prep.v).
//
// SMOOTH SHADING (2026-11-12, main's design: 4a6240a, with the 80 MHz branch's burst pick b4c0c10): each corner has
// its own colour. A triangle whose 3 colours are all the same is FLAT: one pass, as above, and its card has slot A
// only. Otherwise it's SMOOTH: it goes through the stations 5 TIMES in a row (one "pass" each), with
// different corner values for the plane each time:
//   pass 0: the distances (the depth plane, as above)
//   pass 1 - 4: colour channel h = pass - 1 (0 = blue, 1 = green, 2 = red, 3 = alpha): P = colour x q / 512, where q
//               is the corner's distance value (1 / distance). P is what steps evenly across the screen (colour on its
//               own doesn't, in perspective); the raster divides it by q again, per quad.
// So the 4 colour planes reuse the depth plane's stations: no more DSP blocks. The card station keeps pass 0's card,
// collects the 4 colour planes into SLOT B (the card's
// bytes 64 - 127: channel h's plane C, A, B at bits h x 96), and writes 4 bursts instead of 2.
//
// TEXTURES (2026-11-16; docs/GPU_textures_plan.md, the numbers checked in test/texture/tex_fixed.py): a TEXTURED
// triangle has a texture position (u, v) at each corner (signed, 1/256 texel, within +-8,192 texels). Like a colour,
// u doesn't step evenly across the screen in perspective, but U = u x q does (q = the corner's distance value), and
// the raster divides by q again. So two more passes go through the stations: pass 5 with U, pass 6 with V.
//   1. THE PRODUCTS u x q and v x q for the 3 corners (6 numbers of up to 54 bits) are made once, beside the line,
//      while the triangle's other passes go in (2 clocks: the u's, then the v's, on 3 multipliers).
//   2. ONE SHIFT s (0 .. 28) for the triangle: the smallest that brings every one of the 6 into -2^26 .. 2^26 - 1. A
//      triangle's planes then use their 27 bits fully whether it is near (q big) or far (q small).
//   3. Each value goes in as (product >> s) + 2^26: always positive, 27 bits (worked out beside the line too, on 3
//      shifters, 2 more clocks: the stations get ready-made numbers). The plane stations take values as
//      UNSIGNED (a distance, a colour x q) and divide by the area, so a negative number can't simply wrap. Adding
//      the same 2^26 to all 3 corners changes only the plane's C, not A or B (the three lines' a's add up to 0, and
//      their b's); the raster takes it off again by reading the 27-bit value with its top bit turned over.
//   4. TOO STEEP: if a plane's A or B doesn't fit 27 bits (a triangle thinner than a pixel whose whole u range passes
//      inside one pixel), the card says so, and the raster uses the texture's smallest mipmap (1 texel: the position
//      doesn't matter there) instead of trusting a wrapped slope.
// A textured card always has slot B (4 bursts), flat or smooth. Its bits: 462 = textured; 464 - 471 the texture
// slot; 472 - 476 s; 477 too steep; and the two planes as 162 bits {V.B, V.A, V.C, U.B, U.A, U.C} (27 bits each,
// wrapping like the others): their low 128 bits in slot B's bits 384 - 511 (the card's 896 - 1023), their top 34 in
// slot A's bits 478 - 511. A textured flat triangle takes 3 passes, a textured smooth one 7.
//
// THE WRITE QUEUE (2026-12-11, more triangles): the card station drops each burst of its card into a small queue
// (card_write_queue, at the end of this file), one per clock, and the queue sends them on to the GPU's memory door.
// Before, the card station waited at the door itself, and setup is last in the door's order: a card waiting there
// held the whole line, so no new triangle went in. The queue sends in RUNS: it starts asking once START bursts wait
// (or the frame is ending), then keeps asking until it is empty (each change of part at the door is a DDR3 row change).
// The FRAME'S END waits for the queue: "flushed" only once it is empty. Then every card is in the door's own buffer
// before binning is told to end, and the back half reads the cards through the same door, in order after them.

module setup #(
    parameter [16:0] MAX_CARDS = 17'd131071          //cards per frame (one less than 131,072: 17 bits)
) (
    input wire clk,
    input wire reset,

    //===== Orders =====
    input wire frame_begin,                 //1 for one clock: a new frame (card numbers start at 0 again)
    input wire [24:0] cards_start,          //  (with frame_begin) where the cards go in DDR3, in bursts
    input wire frame_end,                   //1 for one clock: no more triangles this frame
    output reg frame_flushed,               //1 for one clock: every card of the frame is written and handed on
    output wire busy,
    output reg overflow,                    //1 = more than MAX_CARDS triangles this frame (the rest dropped)
    output reg [16:0] cards_made,           //how many cards this frame
    output reg [31:0] dropped_back,         //triangles dropped for facing away
    output reg [31:0] dropped_flat,         //  ... for having no area
    output reg [31:0] dropped_off_screen,   //  ... for missing the screen

    //===== Triangles in (from projection): held while tri_valid = 1, taken on a tick with tri_ready = 1 =====
    input wire tri_valid,
    output wire tri_ready,
    input wire signed [15:0] x0, y0,        //corner 0: screen position in 1/16 pixel
    input wire signed [15:0] x1, y1,        //corner 1
    input wire signed [15:0] x2, y2,        //corner 2
    input wire [31:0] z0, z1, z2,           //each corner's distance (1 / distance: bigger = closer)
    input wire [95:0] colour,               //the 3 corner colours, 0xAARRGGBB (corner k's at k x 32)
    input wire [3:0] switches,              //0 depth test, 1 depth write, 2 colour write, 3 hide back faces
    input wire [1:0] blend,                 //(transparency, 2026-11-19) the blend mode (the card's bits 422 - 423)
    input wire fogged,                      //1 = fog it (the card's bit 459)
    input wire textured,                    //(textures, 2026-11-16) 1 = textured: its slot and its corners' u, v
    input wire [7:0] texture_slot,
    input wire [191:0] uvs,                 //corner k's u at bits 64 x k, v at 64 x k + 32 (signed, 1/256 texel)

    //===== To binning =====
    output reg card_valid,
    input wire card_ready,
    output reg [16:0] card_number,
    output wire [15:0] box_left, box_right, box_top, box_bottom,

    //===== Writing cards into DDR3 =====
    output wire mem_req,
    output wire [2:0] mem_cmd,
    output wire [28:0] mem_addr,
    output wire [255:0] mem_wr_data,
    output wire [31:0] mem_wr_mask,
    input wire mem_grant
);

localparam CMD_WRITE = 3'b000;
assign mem_cmd = CMD_WRITE;
assign mem_wr_mask = 32'd0;              //write all 32 bytes

reg [24:0] cards_area;                   //this frame's cards start

//==================================================================================================================
//  The assembly line moves together: it only stops when the last station has a finished pass and the card is busy
//==================================================================================================================
reg card_full;                           //station CARD: a card is being written / handed on
localparam LAST = 22;                    //the last station (C)
reg [LAST:0] full;                       //which stations hold an item (0 = OPERANDS ... 22 = C)
//WHAT KIND OF ITEM is at each station (2026-11-17; only looked at where "full" is 1):
reg [LAST:0] is_lines;                   //1 = a LINES item (the triangle's lines and area), 0 = a PLANE item
reg [LAST:0] is_b;                       //0 = the A half (the a's, x), 1 = the B half (the b's, y)
//the card station only takes the B half of a PLANE item (a pass is complete with it); every other item passes
//through the last station without waiting for the card
reg pass_last;                           //station 22 holds the B half of a pass
wire advance = !(pass_last && card_full);
//4 copies of "advance" for the 4 groups of stations below (one signal moving all of their registers was too
//slow for 100 MHz: timing rule 5), each from its own register copies of pass_last and card_full (syn_preserve: so
//the tool can't merge them back into one)
(* syn_preserve = 1 *) reg [3:0] last_full_c;
(* syn_preserve = 1 *) reg [3:0] card_full_c;
wire advance_g0 = !(last_full_c[0] && card_full_c[0]);     //stations 0 - 3
wire advance_g1 = !(last_full_c[1] && card_full_c[1]);     //the sums' wait (3 - 14)
wire advance_g2 = !(last_full_c[2] && card_full_c[2]);     //stations 15 - 18
wire advance_g3 = !(last_full_c[3] && card_full_c[3]);     //stations 19 - 22

//==================================================================================================================
//  HOLD: the triangle being fed in, one item per clock
//==================================================================================================================
reg h_full;
reg h_lines;                             //its 2 LINES items have not both gone in yet
reg h_half;                              //the half going in next: 0 = A, 1 = B
reg [2:0] h_pass;                        //the pass going in next (0 .. 6)
reg [2:0] h_last;                        //its last pass: 0 (flat), 4 (smooth) or 6 (textured)
reg h_smooth;                            //its 3 corner colours differ: passes 1 - 4
reg h_textured;                          //it has a texture: passes 5 and 6
reg [7:0] h_slot;
reg signed [21:0] h_v0, h_v1, h_v2;      //the corners' v (their u's go straight to the multipliers: see below)
reg signed [15:0] hx0, hy0, hx1, hy1, hx2, hy2;
reg signed [16:0] hox0, hoy0, hox1, hoy1, hox2, hoy2;   //8 - each (2026-12-04: see where they are set)
reg [31:0] hz0, hz1, hz2;
reg [95:0] h_colour;
reg [3:0] h_switches;
reg [1:0] h_blend;
reg h_fogged;
`ifdef SETUP_RATE_DIV
//(SIMULATION ONLY, 2026-11-15: the speed model's "what if setup took an item only every Nth clock" test
// (+define+SETUP_RATE_DIV=2 .. 8). Never defined in a build.)
reg [2:0] rate_count = 3'd0;
always @(posedge clk) rate_count <= (rate_count == `SETUP_RATE_DIV - 1) ? 3'd0 : rate_count + 1'b1;
wire rate_phase = (rate_count == 3'd0);
`else
wire rate_phase = 1'b1;
`endif
reg texture_ready;                       //the triangle's texture products and shift are worked out (see below)
reg [2:0] texture_step;                  //the texture numbers' step (0 = nothing to do; see below)

//----- WHICH WAY ROUND, from the LINES items (stations 2 and 3; declared here: the hold waits for it) -----
reg signed [50:0] s_sum;                 //station 2: the 3 products added
reg signed [35:0] area_part;             //station 3: the LINES A item's sum (c0 + c1 + c2's first halves)
reg flip_known;                          //the triangle in the hold has its area's sign (in flip_reg)
reg flip_reg;                            //the area is negative: the back
reg flat_reg;                            //the area is 0
wire signed [35:0] area_now = area_part + s_sum[35:0];      //with the LINES B item at station 2: the area
wire lines_at_sums = full[2] && is_lines[2] && is_b[2];      //the LINES B item is at station 2
//the sign for the PLANE item going in: straight from the adder on the clock the LINES B item is at station 2 (a
//clock sooner than from flip_reg: a flat triangle then takes 6 clocks, not 7), from the register afterwards
wire flip_now = lines_at_sums ? area_now[35] : flip_reg;
wire lines_done = flip_known || lines_at_sums;

//(2026-11-17) the 3 multipliers "something x a corner's distance" are busy with the texture's v x q during step 2: a
//colour pass (1 - 4), which needs them for colour x distance, would wait that one clock. (It can't happen any more:
//step 2 is the triangle's 2nd clock and its first colour pass goes in on its 8th. Kept as the rule it is.)
wire multipliers_taken = (texture_step == 3'd2) && (h_pass != 3'd0);
//an item goes into station 0 this clock: the LINES items at once; the PLANE items once the area's sign is there (the
//texture passes only once their numbers are ready)
wire issue = h_full && advance && rate_phase
             && (h_lines || (lines_done && (h_pass < 3'd5 || texture_ready) && !multipliers_taken));
wire last_item = !h_lines && h_half && (h_pass == h_last);    //the B half of the triangle's last pass
wire h_free = !h_full || (issue && last_item);                //the hold can take the next triangle
assign tri_ready = h_free;
wire take_in = tri_valid && h_free;
wire take_new = issue;

always @(posedge clk) begin
    if (reset)
        h_full <= 1'b0;
    else if (take_in) begin
        //(the triangle's plain numbers, hx0 .. h_fogged, are loaded below: THE HOLD'S NUMBERS)
        h_pass <= 3'd0;
        h_lines <= 1'b1;  h_half <= 1'b0;
        h_smooth <= !(colour[31:0] == colour[63:32] && colour[63:32] == colour[95:64]);
        h_textured <= textured;
        h_last <= textured ? 3'd6 : (colour[31:0] == colour[63:32] && colour[63:32] == colour[95:64]) ? 3'd0 : 3'd4;
        h_full <= 1'b1;
    end else if (issue) begin
        h_half <= !h_half;                                           //A, then B
        if (h_half) begin                                            //that was a B half:
            if (h_lines) h_lines <= 1'b0;                            //  the LINES items are in: the passes next
            else if (h_pass == h_last) h_full <= 1'b0;
            else if (h_pass == 3'd0 && !h_smooth) h_pass <= 3'd5;    //  flat and textured: straight to the texture passes
            else h_pass <= h_pass + 1'b1;
        end
    end
    //the area's sign is known from the clock the LINES B item leaves station 2
    if (take_in) flip_known <= 1'b0;
    else if (lines_at_sums && advance) flip_known <= 1'b1;
end

//----- THE HOLD'S NUMBERS: loaded by 4 copies of "take_in" (2026-11-18) -----
//"take_in" is made late in the clock (texture_step -> issue -> h_free, with projection's "valid") and it switched
//all 379 of the hold's registers: its last wire alone was 6.2 ns of the 12.5 (build NE_r0: 82 failing paths).
//Gowin's fan-out limit (syn_maxfan) did nothing to it. So the hold's few state bits (full, lines, half, pass, last)
//are kept 4 times over (syn_preserve: Gowin must not make them one again), each copy works out its own "take_in"
//and loads a quarter of the numbers. Every copy holds what the hold's own state holds, on every clock.
//(The numbers are not held back by reset as they were: while reset is on the hold is empty and nothing reads them.)
wire [3:0] take_c;
genvar tk;
generate for (tk = 0; tk < 4; tk = tk + 1) begin : take_copy
    (* syn_preserve = 1 *) reg f_full;
    (* syn_preserve = 1 *) reg f_lines;
    (* syn_preserve = 1 *) reg f_half;
    (* syn_preserve = 1 *) reg [2:0] f_pass;
    (* syn_preserve = 1 *) reg [2:0] f_last;
    wire f_last_item = !f_lines && f_half && (f_pass == f_last);
    assign take_c[tk] = tri_valid && (!f_full || (issue && f_last_item));
    always @(posedge clk) begin
        if (reset)
            f_full <= 1'b0;
        else if (take_c[tk]) begin
            f_pass <= 3'd0;
            f_lines <= 1'b1;  f_half <= 1'b0;
            f_last <= textured ? 3'd6 : (colour[31:0] == colour[63:32] && colour[63:32] == colour[95:64]) ? 3'd0 : 3'd4;
            f_full <= 1'b1;
        end else if (issue) begin
            f_half <= !f_half;
            if (f_half) begin
                if (f_lines) f_lines <= 1'b0;
                else if (f_pass == f_last) f_full <= 1'b0;
                else if (f_pass == 3'd0 && !h_smooth) f_pass <= 3'd5;
                else f_pass <= f_pass + 1'b1;
            end
        end
    end
end endgenerate
wire signed [15:0] x0_kept /* synthesis syn_keep = 1 */;
wire signed [15:0] y0_kept /* synthesis syn_keep = 1 */;
wire signed [15:0] x1_kept /* synthesis syn_keep = 1 */;
wire signed [15:0] y1_kept /* synthesis syn_keep = 1 */;
wire signed [15:0] x2_kept /* synthesis syn_keep = 1 */;
wire signed [15:0] y2_kept /* synthesis syn_keep = 1 */;
assign x0_kept = x0;  assign y0_kept = y0;  assign x1_kept = x1;
assign y1_kept = y1;  assign x2_kept = x2;  assign y2_kept = y2;
always @(posedge clk) if (take_c[0]) begin
    hx0 <= x0;  hy0 <= y0;  hx1 <= x1;  hy1 <= y1;  hx2 <= x2;  hy2 <= y2;
    //(2026-12-04, timing) "8 - x" and "8 - y" of each corner, worked out as the corners come in: off0 - off2 below
    //were "8 - (x or y)": a subtract and then a pick, 10 gates in a row into o_value (build H7_r2). Now only the pick.
    //(2026-12-05, fix P) from KEPT copies of the corners (below). The corners come from the triangle buffer's pick
    //(slot 0 or slot 1), and Gowin folded that pick INTO each "8 -": no adder cells at all, 11 single steps in a row
    //(triangle_buffer -> hoy2: -0.39 ns in H21). With a kept wire between the pick and the subtract it builds the
    //subtract on the carry chain (tried alone: 0 adder cells + 41 LUTs without the wire, 16 adder cells with it).
    hox0 <= 17'sd8 - x0_kept;  hoy0 <= 17'sd8 - y0_kept;  hox1 <= 17'sd8 - x1_kept;
    hoy1 <= 17'sd8 - y1_kept;  hox2 <= 17'sd8 - x2_kept;  hoy2 <= 17'sd8 - y2_kept;
end
always @(posedge clk) if (take_c[1]) begin
    hz0 <= z0;  hz1 <= z1;  hz2 <= z2;
end
always @(posedge clk) if (take_c[2]) h_colour <= colour;
always @(posedge clk) if (take_c[3]) begin
    h_switches <= switches;  h_fogged <= fogged;  h_blend <= blend;
    h_slot <= texture_slot;
    h_v0 <= uvs[53:32];  h_v1 <= uvs[117:96];  h_v2 <= uvs[181:160];
end

//==================================================================================================================
//  THE TEXTURE NUMBERS (beside the line, while the triangle's first items go in): the 6 products, the shift
//==================================================================================================================
//   step 1: u x q for the 3 corners      step 2: v x q      step 3: how big are they (all 6 OR-ed together)
//   step 4: the size + 1/16,384 of itself (THE MARGIN: the planes' A, B, C are rounded, so a point inside the triangle
//           can come out a little past the biggest corner value, up to ~2,500; this keeps every corner value 4,096
//           away from the field's ends, so nothing inside the triangle wraps around)
//   step 5: the shift s                  step 6: the 3 U values = (u x q >> s) + 2^26        step 7: the 3 V values; ready
reg signed [21:0] tm0, tm1, tm2;         //the multipliers' texture numbers: the u's, then the v's
reg signed [54:0] pu0, pu1, pu2;         //u x q
reg signed [54:0] pv0, pv1, pv2;         //v x q
reg [53:0] texture_size;                 //every product's size, OR-ed: its top bit = the biggest one's
reg [4:0] texture_shift;                 //s
reg [26:0] tu0, tu1, tu2;                //the U pass's corner values
reg [26:0] tv0, tv1, tv2;                //the V pass's

//a texture number times a distance (a distance is unsigned: give it a 0 sign bit): 22 x 33 bits, one DSP pair
function signed [54:0] times_q(input signed [21:0] t, input [31:0] q);
    times_q = t * $signed({1'b0, q});
endfunction
//a product's size, for finding how far to shift: its bits below the sign, turned over if it is negative. Its length L
//is the smallest with -2^L <= product < 2^L (no subtracting needed, and exact: -2^L itself still fits L bits + sign)
function [53:0] size_of(input signed [54:0] p);
    size_of = p[53:0] ^ {54{p[54]}};
endfunction
//how many bits a number takes (0 for 0)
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
function [5:0] length_of(input [53:0] v);             //(the highest 1's place + 1 = the place in v moved up one bit)
    length_of = top_one({9'd0, v, 1'b0});
endfunction
wire [5:0] texture_length = length_of(texture_size);
//a corner value: (product >> s) + 2^26 = the shifted product's bottom 27 bits with the top one turned over
function [26:0] texture_value(input signed [54:0] product, input [4:0] s);
    reg signed [54:0] moved;
    begin
        moved = product >>> s;
        texture_value = {!moved[26], moved[25:0]};
    end
endfunction
//THE 3 MULTIPLIERS (one per corner, 22 x 33 bits), SHARED (2026-11-17): at steps 1 and 2 they make u x q and v x q; on
//every other clock colour channel x distance for the pass going into station 0 (a colour, 8 bits, with 0s on top).
//Before, the colour passes had 3 multipliers of their own (8 x 32 bits) that worked on at most 4 clocks a triangle.
function [7:0] channel_of(input [31:0] corner_colour, input [2:0] pass);
    case (pass)
        3'd1: channel_of = corner_colour[7:0];
        3'd2: channel_of = corner_colour[15:8];
        3'd3: channel_of = corner_colour[23:16];
        default: channel_of = corner_colour[31:24];
    endcase
endfunction
wire texture_multiply = (texture_step == 3'd1) || (texture_step == 3'd2);
wire signed [21:0] times0 = texture_multiply ? tm0 : $signed({14'd0, channel_of(h_colour[31:0], h_pass)});
wire signed [21:0] times1 = texture_multiply ? tm1 : $signed({14'd0, channel_of(h_colour[63:32], h_pass)});
wire signed [21:0] times2 = texture_multiply ? tm2 : $signed({14'd0, channel_of(h_colour[95:64], h_pass)});
wire signed [54:0] product0 = times_q(times0, hz0);
wire signed [54:0] product1 = times_q(times1, hz1);
wire signed [54:0] product2 = times_q(times2, hz2);

//the 3 shifters do the U values at step 5 and the V values at step 6
wire v_turn = (texture_step == 3'd7);
wire signed [54:0] shift_in0 = v_turn ? pv0 : pu0;
wire signed [54:0] shift_in1 = v_turn ? pv1 : pu1;
wire signed [54:0] shift_in2 = v_turn ? pv2 : pu2;

always @(posedge clk) begin
    if (reset) begin
        texture_step <= 3'd0;
        texture_ready <= 1'b0;
    end else if (take_in) begin
        tm0 <= uvs[21:0];  tm1 <= uvs[85:64];  tm2 <= uvs[149:128];       //the u's
        texture_ready <= 1'b0;
        texture_step <= textured ? 3'd1 : 3'd0;
    end else begin
        case (texture_step)
            3'd1: begin
                pu0 <= product0;  pu1 <= product1;  pu2 <= product2;
                tm0 <= h_v0;  tm1 <= h_v1;  tm2 <= h_v2;                     //the v's next
                texture_step <= 3'd2;
            end
            3'd2: begin
                pv0 <= product0;  pv1 <= product1;  pv2 <= product2;
                texture_step <= 3'd3;
            end
            3'd3: begin
                texture_size <= size_of(pu0) | size_of(pu1) | size_of(pu2) | size_of(pv0) | size_of(pv1) | size_of(pv2);
                texture_step <= 3'd4;
            end
            3'd4: begin
                texture_size <= texture_size + {14'd0, texture_size[53:14]};      //(under 2^54: a product is under 2^53)
                texture_step <= 3'd5;
            end
            3'd5: begin
                texture_shift <= (texture_length > 6'd26) ? texture_length - 6'd26 : 5'd0;
                texture_step <= 3'd6;
            end
            3'd6: begin
                tu0 <= texture_value(shift_in0, texture_shift);  tu1 <= texture_value(shift_in1, texture_shift);
                tu2 <= texture_value(shift_in2, texture_shift);
                texture_step <= 3'd7;
            end
            3'd7: begin
                tv0 <= texture_value(shift_in0, texture_shift);  tv1 <= texture_value(shift_in1, texture_shift);
                tv2 <= texture_value(shift_in2, texture_shift);
                texture_ready <= 1'b1;
                texture_step <= 3'd0;
            end
            default: ;
        endcase
    end
end

//==================================================================================================================
//  Station 0: OPERANDS (what the item going in multiplies: 3 steps x 3 values)
//==================================================================================================================
//THE 3 STEPS: the lines' a's (an A half: differences of the corners' y) or b's (a B half: differences of their x),
//without their "x 16":   a0 = y1 - y2,  a1 = y2 - y0,  a2 = y0 - y1;    b0 = x2 - x1,  b1 = x0 - x2,  b2 = x1 - x0
//So with c = the corners' y (A) or x (B), the 3 subtractions are c1 - c2, c2 - c0, c0 - c1, TURNED AROUND for a B
//half, and turned around once more when the triangle is the wrong way round (a PLANE item of a back face: see the top).
wire signed [15:0] c_step0 = h_half ? hx0 : hy0;
wire signed [15:0] c_step1 = h_half ? hx1 : hy1;
wire signed [15:0] c_step2 = h_half ? hx2 : hy2;
wire turn = h_half ^ (!h_lines && flip_now);
//p - q, or q - p when turned.
//(2026-12-05, fix I) BOTH subtractions are made, each with its own adder, straight from the hold's registers, and
//"turn" only picks one at the end. Before, one adder did both ("q - p = p - q - 1 with every bit turned over") and
//turn went INTO it: the area's 36-bit adder -> its sign -> turn (52 loads) -> this adder -> the multiplier's input,
//the path that failed in H15, H16 and H17 alike (-0.75 ns in H17). The same numbers on the same clock.
//(kept wires: so the two adders are not folded back into one with turn in front of it)
wire signed [16:0] step0_ahead /* synthesis syn_keep = 1 */;
wire signed [16:0] step1_ahead /* synthesis syn_keep = 1 */;
wire signed [16:0] step2_ahead /* synthesis syn_keep = 1 */;
wire signed [16:0] step0_back /* synthesis syn_keep = 1 */;
wire signed [16:0] step1_back /* synthesis syn_keep = 1 */;
wire signed [16:0] step2_back /* synthesis syn_keep = 1 */;
assign step0_ahead = {c_step1[15], c_step1} - {c_step2[15], c_step2};
assign step1_ahead = {c_step2[15], c_step2} - {c_step0[15], c_step0};
assign step2_ahead = {c_step0[15], c_step0} - {c_step1[15], c_step1};
assign step0_back = {c_step2[15], c_step2} - {c_step1[15], c_step1};
assign step1_back = {c_step0[15], c_step0} - {c_step2[15], c_step2};
assign step2_back = {c_step1[15], c_step1} - {c_step0[15], c_step0};
wire signed [16:0] step0 = turn ? step0_back : step0_ahead;
wire signed [16:0] step1 = turn ? step1_back : step1_ahead;
wire signed [16:0] step2 = turn ? step2_back : step2_ahead;

//THE OTHER COORDINATE (x for an A half, y for a B half), as "8 - it" (8 = half a pixel: pixel (0, 0)'s centre):
//   a LINES item multiplies line k's step with it for the corner the line starts from (line 0: corner 1, line 1:
//   corner 2, line 2: corner 0):  c = b.(8 - I.y) + a.(8 - I.x)
//   a PLANE item takes corner 0's along to station 20: the tilt A.(8 - x0) or B.(8 - y0)
wire signed [16:0] off0 = h_half ? hoy0 : hox0;
wire signed [16:0] off1 = h_half ? hoy1 : hox1;
wire signed [16:0] off2 = h_half ? hoy2 : hox2;

//THE 3 VALUES of a PLANE item, one per corner: the distance (pass 0), colour channel (pass - 1) x distance / 512
//(passes 1 - 4), or the texture values, ready-made beside the line (passes 5 and 6)
//(/ 512, not 256: P stays under 2^31 even right at the near limit, so a slightly negative P just outside a triangle
//still reads as negative in the raster. The product is 41 bits: [40:9] = / 512, main's 379c586 fix)
//(the product: from the shared multipliers above)
function [31:0] pass_value(input [31:0] z, input signed [54:0] product, input [26:0] u, input [26:0] v, input [2:0] pass);
    pass_value = (pass == 3'd0) ? z : (pass == 3'd5) ? {5'd0, u} : (pass == 3'd6) ? {5'd0, v} : product[40:9];
endfunction
wire [31:0] corner_value0 = pass_value(hz0, product0, tu0, tv0, h_pass);
wire [31:0] corner_value1 = pass_value(hz1, product1, tu1, tv1, h_pass);
wire [31:0] corner_value2 = pass_value(hz2, product2, tu2, tv2, h_pass);
//what multiplier k gets: a LINES item the "8 - other coordinate" of line k's first corner, a PLANE item corner k's
//value (unsigned: a 0 sign bit on top)
wire signed [32:0] value0 = h_lines ? {{16{off1[16]}}, off1} : {1'b0, corner_value0};
wire signed [32:0] value1 = h_lines ? {{16{off2[16]}}, off2} : {1'b0, corner_value1};
wire signed [32:0] value2 = h_lines ? {{16{off0[16]}}, off0} : {1'b0, corner_value2};

reg signed [16:0] o_step0, o_step1, o_step2;
reg signed [32:0] o_value0, o_value1, o_value2;
reg o_first;                             //a PLANE item of pass 0 (the triangle queue is written with it)

//----- THE RIDE (block RAM, delay_ram.v: written at one place and read some places behind) -----
//What a PLANE item needs again near the end of the line waits in block RAM and comes out exactly at the station that
//uses it (the block RAM's output IS that station's register):
//   "8 - corner 0's x" (A half) or "8 - corner 0's y" (B half), 17 bits     out with station 19: TILT multiplies with it
//   corner 0's value in this pass and the pass (35 bits)                   out with station 21: C subtracts from it
//   (pass 6's value has only 27 bits: the texture shift s rides in the 5 bits on top; only C's low 27 bits are used)
wire signed [16:0] n_off;                //with station 19's registers
delay_ram #(.WIDTH(17), .DELAY(20), .START(0)) ride_corner (.clk(clk), .advance(advance), .in(off0), .out(n_off));
wire [31:0] v_z0;                        //with station 21's registers
wire [2:0] v_pass;
//(2026-12-05, fix J) the ride's FIRST station is a plain register, the other 21 are the memory: the same numbers out
//on the same clocks. The value comes late (the texture step's pick -> the shared multiplier -> 3 picks), and the
//memory's data input sat far from that logic: -0.69 ns in H17, in every build's worst list. A register can sit beside it.
reg [34:0] ride_value_in;
always @(posedge clk)
    if (advance) ride_value_in <= {h_pass, (h_pass == 3'd6) ? texture_shift : corner_value0[31:27], corner_value0[26:0]};
delay_ram #(.WIDTH(35), .DELAY(21), .START(1)) ride_value (.clk(clk), .advance(advance),
    .in(ride_value_in),
    .out({v_pass, v_z0}));

//==================================================================================================================
//  Stations 1 - 3: PRODUCTS, SUMS, the area
//==================================================================================================================
reg signed [49:0] q0, q1, q2;            //station 1: step k x value k (17 x 33 bits: one DSP block each)
//(2026-12-05) the products on NAMED wires: the multiplier blocks then get these names (q0_now_0_s ...) instead of a
//number that changes whenever this file does (console.cst pins them by name)
wire signed [49:0] q0_now = o_step0 * o_value0;
wire signed [49:0] q1_now = o_step1 * o_value1;
wire signed [49:0] q2_now = o_step2 * o_value2;
reg signed [33:0] l_c0, l_c1, l_c2;      //station 2 (LINES items): each line's c (under 2^32.01 either way: 34 bits)
reg [35:0] s_size;                       //station 3 (the LINES B item): the area without its sign, for the reciprocal

function signed [15:0] smallest(input signed [15:0] p, input signed [15:0] q, input signed [15:0] r);
    smallest = (p < q) ? ((p < r) ? p : r) : ((q < r) ? q : r);
endfunction
function signed [15:0] largest(input signed [15:0] p, input signed [15:0] q, input signed [15:0] r);
    largest = (p > q) ? ((p > r) ? p : r) : ((q > r) ? q : r);
endfunction

//==================================================================================================================
//  THE TRIANGLE QUEUE: what belongs to the whole triangle, written once, read at the card station (2026-11-17)
//==================================================================================================================
//Before, the card's own numbers (353 bits) rode along with EVERY pass in a delay memory. Now each triangle has one
//place in a small first-in first-out queue (block RAM, 32 places; at most 6 triangles are in the line at a time):
//   written in two halves, as the triangle's first two PLANE items (pass 0's A half, then its B half) sit at
//   station 0: by then the area's sign is known, and station 0's 3 steps ARE the card's a's (then its b's)
//   read at the card station; the next place comes up when pass 0 has been taken there
//   FIRST HALF (144 bits): the a's, and from the hold (the triangle is still in it): the box, colour, switches,
//                          the texture slot, smooth / textured, why it would be dropped, and the blend mode
//                          (2026-11-19: 2 bits at the top)
//   SECOND HALF (153 bits): the b's and the 3 c's
//A FLIPPED triangle's lines 1 and 2 trade places (its steps are turned around already, at station 0).

//The box, in whole pixels (/ 16 = drop 4 bits, rounding down), then cut to the screen (0 .. 1279 across, 0 .. 719
//down). Kept as 11 + 11 + 10 + 10 bits: a triangle whose box does not fit those misses the screen and is dropped.
wire signed [15:0] h_left   = smallest(hx0, hx1, hx2) >>> 4;
wire signed [15:0] h_right  = largest(hx0, hx1, hx2)  >>> 4;
wire signed [15:0] h_top    = smallest(hy0, hy1, hy2) >>> 4;
wire signed [15:0] h_bottom = largest(hy0, hy1, hy2)  >>> 4;
wire d_misses = (h_right < 0) || (h_left > 16'sd1279) || (h_bottom < 0) || (h_top > 16'sd719);
wire [15:0] d_left   = (h_left < 0)            ? 16'd0    : h_left;
wire [15:0] d_right  = (h_right > 16'sd1279)   ? 16'd1279 : h_right;
wire [15:0] d_top    = (h_top < 0)             ? 16'd0    : h_top;
wire [15:0] d_bottom = (h_bottom > 16'sd719)   ? 16'd719  : h_bottom;
wire d_back_hidden = flip_reg && h_switches[3];              //"hide back faces" is switch 3

//station 0's steps in the card's order (lines 1 and 2 trade places when flipped)
wire signed [16:0] card_step0 = o_step0;
wire signed [16:0] card_step1 = flip_reg ? o_step2 : o_step1;
wire signed [16:0] card_step2 = flip_reg ? o_step1 : o_step2;

//THE TOP-LEFT RULE: a pixel centre exactly ON an edge that two triangles share must belong to only one of them
//(otherwise both draw it, and which one wins depends on a tie in depth; later, a see-through edge would be blended
//twice). The rule real GPUs use: it belongs to the triangle for which that edge is a LEFT edge (the inside is to its
//right: a > 0) or a TOP edge (flat, with the inside below it: a = 0, b > 0). On every other edge, "on the edge" must
//count as outside: c - 1 there turns the raster's E >= 0 into E > 0 (E is a whole number).
//(a and b: the card's own, already turned around if flipped. The a's go by one clock before the b's: remembered as
// "above 0" and "exactly 0", 2 bits a line)
reg [2:0] a_above, a_level;
wire [2:0] top_left = {a_above[2] || (a_level[2] && card_step2 > 0),
                       a_above[1] || (a_level[1] && card_step1 > 0),
                       a_above[0] || (a_level[0] && card_step0 > 0)};
//One line's c as the card has it: turned around if the triangle is flipped, then - 1 unless it is a top-left edge.
//In ONE add (turning around and then subtracting 1 would be two long adds in a row):
//   not flipped:   c        (top-left)      or  c - 1          = c + (all ones)
//   flipped:      -c = ~c + 1  (top-left)   or  -c - 1 = ~c    (~c: every bit of c turned over)
function signed [33:0] card_c(input signed [33:0] c, input is_top_left, input flip);
    reg [33:0] turned, extra;
    begin
        turned = flip ? ~c : c;
        extra  = flip ? {33'd0, is_top_left} : {34{!is_top_left}};
        card_c = turned + extra;
    end
endfunction
wire signed [33:0] d_c0 = card_c(l_c0, top_left[0], flip_reg);
wire signed [33:0] d_c1 = card_c(flip_reg ? l_c2 : l_c1, top_left[1], flip_reg);
wire signed [33:0] d_c2 = card_c(flip_reg ? l_c1 : l_c2, top_left[2], flip_reg);

localparam FIRST = 3 * 17 + 42 + 32 + 3 + 1 + 8 + 2 + 3 + 2; //144 bits
localparam SECOND = 3 * 17 + 3 * 34;                         //153 bits
wire [FIRST-1:0] first_in = {h_blend, d_misses, d_back_hidden, flat_reg, h_textured, h_smooth,
                             h_textured ? h_slot : 8'd0, h_fogged, h_switches[2:0], h_colour[31:0],
                             d_bottom[9:0], d_top[9:0], d_right[10:0], d_left[10:0],
                             card_step2, card_step1, card_step0};
wire [SECOND-1:0] second_in = {d_c2, d_c1, d_c0, card_step2, card_step1, card_step0};
wire first_item = full[0] && !is_lines[0] && o_first;        //a PLANE item of pass 0 is at station 0
wire first_write = advance_g0 && first_item && !is_b[0];
wire second_write = advance_g0 && first_item && is_b[0];

(* syn_ramstyle = "distributed_ram" *) reg [FIRST-1:0] queue_first [0:31];      //(LUT memories, 2026-11-17: 32 places took 18 block RAM sites, 1/16 used)
(* syn_ramstyle = "distributed_ram" *) reg [SECOND-1:0] queue_second [0:31];
reg [4:0] queue_in = 5'd0;               //the place being written
reg [4:0] queue_out = 5'd0;              //the place the card station reads
reg [FIRST-1:0] f_first;                 //the block RAMs' outputs: the triangle the card station gets next
reg [SECOND-1:0] f_second;
//(read on every clock: a place is written at least 20 clocks before the card station needs it, and the next place
// comes up at least 4 clocks before its triangle's pass 0 can be there)
always @(posedge clk) begin
    if (first_write) queue_first[queue_in] <= first_in;
    if (second_write) queue_second[queue_in] <= second_in;
    f_first <= queue_first[queue_out];
    f_second <= queue_second[queue_out];
end
always @(posedge clk) begin
    if (reset) queue_in <= 5'd0;
    else if (second_write) queue_in <= queue_in + 5'd1;
    if (first_write) begin
        a_above <= {card_step2 > 0, card_step1 > 0, card_step0 > 0};
        a_level <= {card_step2 == 0, card_step1 == 0, card_step0 == 0};
    end
end

//the queue's front, as the card has it
wire signed [16:0] f_a0 = f_first[16:0], f_a1 = f_first[33:17], f_a2 = f_first[50:34];
wire [10:0] f_left = f_first[61:51], f_right = f_first[72:62];
wire [9:0] f_top = f_first[82:73], f_bottom = f_first[92:83];
wire [31:0] p_colour = f_first[124:93];
wire [2:0] p_switches = f_first[127:125];                    //depth test, depth write, colour write
wire p_fogged = f_first[128];
wire [7:0] p_slot = f_first[136:129];                        //(0 if not textured)
wire [1:0] p_blend = f_first[143:142];                       //the blend mode
wire signed [16:0] f_b0 = f_second[16:0], f_b1 = f_second[33:17], f_b2 = f_second[50:34];
wire signed [33:0] f_c0 = f_second[84:51], f_c1 = f_second[118:85], f_c2 = f_second[152:119];
//a line as the card has it: c (40 bits), a and b (24 bits each: x 16, so 4 zeros below)
function [87:0] card_line(input signed [33:0] c, input signed [16:0] a, input signed [16:0] b);
    card_line = {{3{b[16]}}, b, 4'd0, {3{a[16]}}, a, 4'd0, {6{c[33]}}, c};
endfunction
wire [263:0] p_lines = {card_line(f_c2, f_a2, f_b2), card_line(f_c1, f_a1, f_b1), card_line(f_c0, f_a0, f_b0)};
wire [15:0] p_left = {5'd0, f_left}, p_right = {5'd0, f_right}, p_top = {6'd0, f_top}, p_bottom = {6'd0, f_bottom};
//the few bits the card station DECIDES with go through flip-flops first (not straight from a block RAM's slower
//output); they are there long before the triangle's pass 0 is
reg p_smooth, p_textured, p_flat, p_back_hidden, p_misses;
always @(posedge clk) {p_misses, p_back_hidden, p_flat, p_textured, p_smooth} <= f_first[141:137];

//==================================================================================================================
//  Stations 3 - 14: the reciprocal works; a plane's sum waits alongside
//==================================================================================================================
//The area's size is put in once per triangle (by its LINES B item, at station 3) and stays: the answer is there when
//that item is at station 14, and stays until the next triangle's LINES B item is there: every PLANE item of the
//triangle passes station 14 in between.
wire [35:0] recip_r;
wire [5:0] recip_p;
reciprocal recip (.clk(clk), .advance(advance), .area(s_size), .r(recip_r), .p(recip_p));

//The sum waits 12 stations in LUT memory (delay_lut.v). 51 bits: a step is under 2^16 either way, a corner value
//under 2^32, so three products are under 2^50.
wire signed [50:0] w_sum;                //with station 14's registers
delay_lut #(.WIDTH(51), .DELAY(12), .START(2)) sums_wait (.clk(clk), .advance(advance_g1), .in(s_sum), .out(w_sum));

//==================================================================================================================
//  Stations 15 - 22: A or B = sum x r / 2^(31 + p), rounded; then C from corner 0
//==================================================================================================================
//(the steps are without their "x 16", so the shift is 31 + p where it was 35 + p)
//station 15, PIECES: sum x r in 4 pieces, each one DSP block:
//   sum = top x 2^26 + low     (low = the sum's bottom 26 bits, top = the other 25, with the sign)
//   r   = r_hi x 2^18 + r_lo   (18 bits each)
//   sum x r = (top x r_hi x 2^18 + top x r_lo) x 2^26  +  (low x r_hi x 2^18 + low x r_lo)
//Why pieces: on the chip a multiply is made of DSP blocks (each multiplies about 27 x 18 bits). A bigger multiply
//is several of them, and their answers are added up in ordinary logic: too long for one clock. With only half of r,
//each piece is one block, and the adding of the pieces gets its own stations.
reg signed [43:0] h_th, h_tl;            //top x r_hi, top x r_lo
reg [43:0] h_lh, h_ll;                   //low x r_hi, low x r_lo
reg [5:0] h_p;
function signed [43:0] top_piece(input signed [24:0] top, input [17:0] r_half);
    top_piece = top * $signed({1'b0, r_half});
endfunction
function [43:0] low_piece(input [25:0] low, input [17:0] r_half);
    low_piece = low * r_half;
endfunction

//station 16, PAIRS: top x r = (top x r_hi) x 2^18 + top x r_lo; low x r the same way (the two adds side by side)
reg signed [61:0] g_top;
reg [61:0] g_low;
reg [5:0] g_p;

//station 17, JOIN: top x r x 2^26 + low x r, without its bottom 30 bits (every shift is at least 30)
reg signed [57:0] j_top;
reg [5:0] j_p;
wire signed [61:0] joined = g_top + $signed({26'd0, g_low[61:26]});     //the product / 2^26

//station 18, SHIFT: / 2^p more: the product / 2^(30 + p). One bit is left to drop: PLANE rounds with it.
reg signed [57:0] k_moved;
//THE ROUNDING STOPS AT AN AREA OF 2^30 (p >= 30: a triangle of 4 million pixels and more, corners far off the screen):
//the cards have always been made that way, so it is kept, bit for bit. (The old line made the half as
//"1 << (34 + p)" with "34 + p" worked out in 6 bits: from p = 30 on it wrapped around to a tiny number, and the
//shift then simply rounded down. Changing it would change those triangles' cards: the owner's call.)
reg k_round;

//station 19, PLANE: (that + 1) / 2 = the product / 2^(31 + p), rounded to the nearest: A or B. (+ 0 from p = 30.)
//(Before: + a half of 2^(35 + p) on the whole 128-bit product, then two shifts. The same number: the bits below the
// last one dropped can't change it.)
//(textures) TOO STEEP: A or B doesn't fit the 27 bits a texture plane keeps: the sum before the last bit is dropped
//doesn't fit 28 (its bits 27 and up are not all the same)
reg signed [31:0] n_plane;
reg n_steep;
wire signed [58:0] k_rounded = k_moved + $signed({57'd0, k_round});

//station 20, TILT: A x (8 - x0) or B x (8 - y0)  (positions in 1/16 pixel; 8 = 1/2 pixel: pixel (0, 0)'s centre)
reg signed [31:0] u_plane;
reg [35:0] u_tilt;                       //(only the bottom 36 bits are needed, see SUM)
reg u_steep;
wire signed [48:0] n_tilt = n_plane * n_off;

//station 21, SUM: 8 - A.(8 - x0) - B.(8 - y0) = A.(x0 - 8) + B.(y0 - 8) + 8 (the + 8 makes the / 16 round to the
//nearest). First the A half's part, then the B half's. The numbers wrap around at 32 bits after the / 16, like
//card_prep's and the raster's adds, so only the bottom 36 bits are needed.
reg signed [31:0] v_plane;
reg v_steep;
reg [35:0] v_part;                       //8 - the A half's tilt
reg [35:0] v_sum;                        //... - the B half's

//station 22, C: z0 - that / 16 (v_z0: corner 0's value in this pass, out of the ride's block RAM). The A half leaves
//A here; the pass is complete when its B half arrives.
reg [31:0] p_plane_a, p_plane_b, p_plane_c;
reg p_steep_a;                           //the A half was too steep
reg p_steep;                             //(textures) the pass's A or B was too steep
reg [2:0] p_pass;
reg [4:0] p_shift;                       //(pass 6) the texture shift s

//==================================================================================================================
//  Station CARD: build the card, write it, hand it on
//==================================================================================================================
//The card's registers, in 4 groups, each loaded from ONE place (so on the chip a clear is the flip-flops' own reset
//input and a load their enable; with two places to load from, every one of these registers gets a selector in front):
reg [463:0] card_main;                   //slot A's bits 0 - 463: the triangle itself (from pass 0)
reg [47:0] card_texture;                 //slot A's bits 464 - 511: the texture's slot, shift, "too steep", planes' top
reg [383:0] card_b_colours;              //slot B's bits 0 - 383: the 4 colour planes (smooth triangles)
reg [127:0] card_b_top;                  //slot B's bits 384 - 511: the texture planes' low 128 bits
wire [511:0] card = {card_texture, card_main};
//The box for binning is the card's own (its bits 360 - 423, from pass 0), 2026-11-17: before, 64 more registers took
//a copy of it when the card began to be written. card_valid is only 1 while the card is held still.
assign box_left = card_main[375:360];
assign box_right = card_main[391:376];
assign box_top = card_main[407:392];
assign box_bottom = {6'd0, card_main[417:408]};     //(bits 422 - 423 are the blend mode)
wire [511:0] card_b = {card_b_top, card_b_colours};
//(2026-11-17: the colour planes of passes 1 - 3 and the U plane of pass 5 go straight into their places in slot B.
// Before, they were collected in registers of their own first ("collecting", "texture_u": 369 flip-flops holding
// the same numbers a second time). Slot B is only looked at while its card is being written, and no pass is taken
// at the card station during that time.)
reg steep_u;                             //(textures) the U plane (pass 5) was too steep
//the plane at the card station, as a texture plane keeps it: {B, A, C}, 27 bits each
wire [80:0] p_texture_plane = {p_plane_b[26:0], p_plane_a[26:0], p_plane_c[26:0]};
reg collect_keep;                        //the triangle being collected is kept (pass 0 decided)
//(the triangle being collected, after its pass 0: smooth and textured are its card's bits 461 and 462)
wire collect_smooth = card_main[461];
wire collect_textured = card_main[462];
reg [1:0] burst;                         //which burst of the card is being written next
reg four_bursts;                         //smooth: slot B too (bursts 2, 3)
reg wrote_second, handed;
//the burst the card station offers to the write queue
reg card_req;
//  its address in bursts
reg [24:0] card_addr;
wire [255:0] card_data;
//the write queue can take a burst this clock (a register)
wire queue_room;
//nothing waits in the write queue (a register)
wire queue_empty;

//(harden C, 2026-12-03) "the frame's cards are used up" from a register: the 17-bit compare and keep -> card_valid /
//card_main's 464 enables were one clock (cards_made -> card_valid: 10 levels, a top path in H4_r2 and H4_r0).
//It is a clock behind cards_made, and that is never seen: keep is only used at the card station (pass_last &&
//!card_full), and cards_made only changes (a) where a card is started, which makes card_full 1 for the next clocks, and
//(b) at a frame's start, where this register is cleared on the same clock.
reg full_frame = 1'b0;
always @(posedge clk) full_frame <= !reset && !frame_begin && (cards_made == MAX_CARDS);
wire keep = !p_flat && !p_back_hidden && !p_misses && !full_frame;

//The card's slot A, as card_prep reads it
wire [511:0] new_card = {
    34'd0,                                         //bits 478 - 511: the texture planes' top 34 bits (put in at pass 6)
    1'b0,                                          //bit 477: too steep (put in at pass 6)
    13'd0,                                         //bits 464 - 476: the texture slot (464 - 471: put in at pass 0,
                                                   //  below), the shift s (472 - 476: put in at pass 6)
    1'b0, p_textured, p_smooth, 1'b1,              //bits 460 - 463: slot A used, slot B's colour planes (smooth), textured
    p_fogged, p_switches,                          //bits 456 - 459: switches, fogged (459)
    p_colour,                                      //bits 424 - 455
    p_blend,                                       //bits 422 - 423: the blend mode (2026-11-19: the box's bottom
                                                   //  is 10 bits; the 6 above it were always 0)
    p_bottom[13:0], p_top, p_right, p_left,        //bits 360 - 421: the box
    p_plane_b, p_plane_a, p_plane_c,               //bits 264 - 359: the distance plane (C at pixel (0, 0), A, B)
    p_lines                                        //bits   0 - 263: lines 0, 1, 2 (c, a, b each)
};

wire card_done = card_full && wrote_second && handed;

reg frame_ending;
//(h_full too, 2026-11-12: a triangle waiting in HOLD is still setup's. Main's version left it out: safe there only
//because a lone triangle leaves the hold within a tick; this way it's safe by construction)
assign busy = (full != 0) || h_full || card_full || frame_ending || !queue_empty;

//===== The stations' numbers move up one when the line advances. No reset here: a station's numbers only matter
//when "full" says an item is there, and "full" is reset. (With the reset in this block too, the chip needed
//"not reset AND advance" at every one of these registers: one long wire to all of them, too slow.)
//(What an item leaves behind for a later one (a line's c, the area, the A half's part of a sum) is only loaded when
//"full" says the item is really there.)
always @(posedge clk) begin
    if (advance_g0) begin
        //station 0: OPERANDS
        o_step0 <= step0;  o_step1 <= step1;  o_step2 <= step2;
        o_value0 <= value0;  o_value1 <= value1;  o_value2 <= value2;
        o_first <= !h_lines && (h_pass == 3'd0);

        //station 1: PRODUCTS
        q0 <= q0_now;
        q1 <= q1_now;
        q2 <= q2_now;

        //station 2: SUMS (a PLANE item: its sum. The LINES items: their sums are the area's two parts)
        s_sum <= q0 + q1 + q2;
        //  LINES: each line's c = its A item's product + its B item's
        if (full[1] && is_lines[1]) begin
            l_c0 <= is_b[1] ? l_c0 + q0[33:0] : q0[33:0];
            l_c1 <= is_b[1] ? l_c1 + q1[33:0] : q1[33:0];
            l_c2 <= is_b[1] ? l_c2 + q2[33:0] : q2[33:0];
        end

        //station 3 (LINES): the area = c0 + c1 + c2 = the A item's sum + the B item's; its sign, its size
        if (full[2] && is_lines[2]) begin
            if (!is_b[2])
                area_part <= s_sum[35:0];
            else begin
                flip_reg <= area_now[35];
                flat_reg <= (area_now == 0);
                s_size <= area_now[35] ? -area_now : area_now;
            end
        end
    end
end

//(stations 3 - 14: the sum waits alongside the reciprocal in "sums_wait", moved on by advance_g1)

//(2026-12-05) station 15's 4 pieces on NAMED wires: their multiplier blocks then get these names (piece_th_0_s ...)
//instead of a number that changes whenever this file does (console.cst pins them by name)
wire signed [43:0] piece_th = top_piece(w_sum[50:26], recip_r[35:18]);
wire signed [43:0] piece_tl = top_piece(w_sum[50:26], recip_r[17:0]);
wire [43:0] piece_lh = low_piece(w_sum[25:0], recip_r[35:18]);
wire [43:0] piece_ll = low_piece(w_sum[25:0], recip_r[17:0]);

always @(posedge clk) begin
    if (advance_g2) begin
        //station 15: PIECES
        h_th <= piece_th;  h_tl <= piece_tl;
        h_lh <= piece_lh;  h_ll <= piece_ll;
        h_p <= recip_p;

        //station 16: PAIRS
        g_top <= (h_th <<< 18) + h_tl;
        g_low <= (h_lh << 18) + h_ll;
        g_p <= h_p;

        //station 17: JOIN
        j_top <= joined[61:4];
        j_p <= g_p;

        //station 18: SHIFT
        k_moved <= j_top >>> j_p;
        k_round <= (j_p < 6'd30);
    end
end

always @(posedge clk) begin
    if (advance_g3) begin
        //station 19: PLANE
        n_plane <= k_rounded[32:1];
        n_steep <= !(k_rounded[58:27] == {32{k_rounded[27]}});

        //station 20: TILT (n_off: 8 - corner 0's x or y, out of the ride's block RAM)
        u_plane <= n_plane;
        u_steep <= n_steep;
        u_tilt <= n_tilt[35:0];

        //station 21: SUM
        v_plane <= u_plane;
        v_steep <= u_steep;
        if (full[20] && !is_lines[20]) begin
            if (!is_b[20]) v_part <= 36'd8 - u_tilt;
            else v_sum <= v_part - u_tilt;
        end

        //station 22: C (and the pass, out of the ride's block RAM, alongside)
        if (full[21] && !is_lines[21]) begin
            if (!is_b[21]) begin
                p_plane_a <= v_plane;
                p_steep_a <= v_steep;
            end else begin
                p_plane_b <= v_plane;
                p_plane_c <= v_z0 - v_sum[35:4];
                p_steep <= p_steep_a || v_steep;
                p_pass <= v_pass;
                p_shift <= v_z0[31:27];
            end
        end
    end
end

//----- The card's texture bits and slot B -----
wire at_card = pass_last && !card_full;                              //a pass is at the card station and is taken
wire card_begins = at_card && p_pass == 3'd0 && keep;                //pass 0 of a kept triangle
wire colours_in = at_card && p_pass == 3'd4 && collect_keep;         //pass 4: slot B's colour planes are complete
wire textures_in = at_card && p_pass == 3'd6 && collect_keep;        //pass 6: both texture planes are here
always @(posedge clk) begin
    //slot B's colour planes: the 4 planes of a smooth triangle, each put in as its pass arrives (passes 1 - 3
    //whether the triangle is kept or not: a dropped one's card is never written); 0 for a flat textured one (it has
    //none). (A plain choice of 4 places: "(p_pass - 1) x 96" as an index was built as a real multiplier.)
    if (textures_in && !collect_smooth) card_b_colours <= 384'd0;
    else if (at_card && p_pass == 3'd1) card_b_colours[95:0]    <= {p_plane_b, p_plane_a, p_plane_c};
    else if (at_card && p_pass == 3'd2) card_b_colours[191:96]  <= {p_plane_b, p_plane_a, p_plane_c};
    else if (at_card && p_pass == 3'd3) card_b_colours[287:192] <= {p_plane_b, p_plane_a, p_plane_c};
    else if (colours_in)                card_b_colours[383:288] <= {p_plane_b, p_plane_a, p_plane_c};
    //slot B's top 128 bits: 0 for a plain triangle; the low 128 bits of the texture planes {V.B, V.A, V.C, U.B, U.A,
    //U.C}: the U plane (81 bits) at pass 5, the V plane's low 47 bits at pass 6
    if (colours_in) card_b_top <= 128'd0;
    else if (at_card && p_pass == 3'd5) card_b_top[80:0] <= p_texture_plane;
    else if (textures_in) card_b_top[127:81] <= p_texture_plane[46:0];
    //slot A's bits 464 - 511: at pass 0 the texture slot (464 - 471; 0 if not textured) and 0 above it; at pass 6 the
    //shift (472 - 476), too steep (477) and the planes' top 34 bits (478 - 511: the V plane's top 34)
    if (card_begins) card_texture <= {40'd0, p_slot};
    else if (textures_in) card_texture[47:8] <= {p_texture_plane[80:47], steep_u || p_steep, p_shift};
end

integer i;
//The burst being written: picked from the card by the burst counter, straight from the card registers (2026-11-11:
//loading a 256-bit register on the door's "taken" was the slow path: one signal enabling 256 flip-flops, from the
//door's far-away buffer count). Slot A's two bursts, then for a smooth card slot B's two
//(2026-12-11: it goes into the write queue now, below)
assign card_data = (burst == 2'd0) ? card[255:0]   : (burst == 2'd1) ? card[511:256] :
                   (burst == 2'd2) ? card_b[255:0] : card_b[511:256];

always @(posedge clk) begin
    if (reset) begin
        full <= 0;
        pass_last <= 1'b0;
        card_full <= 1'b0;
        last_full_c <= 4'b0000;
        card_full_c <= 4'b0000;
        card_valid <= 1'b0;
        card_req <= 1'b0;
        frame_flushed <= 1'b0;
        frame_ending <= 1'b0;
        overflow <= 1'b0;
        cards_made <= 0;
        dropped_back <= 0;  dropped_flat <= 0;  dropped_off_screen <= 0;
        queue_out <= 5'd0;
    end else begin
        frame_flushed <= 1'b0;

        //----- orders -----
        if (frame_begin) begin
            cards_area <= cards_start;
            cards_made <= 0;
            overflow <= 1'b0;
            dropped_back <= 0;  dropped_flat <= 0;  dropped_off_screen <= 0;
        end
        if (frame_end) frame_ending <= 1'b1;
        //(and every burst gone from the write queue)
        if (frame_ending && full == 0 && !h_full && !card_full && !tri_valid && queue_empty) begin
            frame_ending <= 1'b0;
            frame_flushed <= 1'b1;
        end

        //----- the assembly line moves one station -----
        if (advance) begin
            full <= {full[LAST-1:0], take_new};
            is_lines <= {is_lines[LAST-1:0], h_lines};
            is_b <= {is_b[LAST-1:0], h_half};
            pass_last <= full[LAST-1] && !is_lines[LAST-1] && is_b[LAST-1];
            last_full_c <= {4{full[LAST-1] && !is_lines[LAST-1] && is_b[LAST-1]}};
        end

        //----- station CARD: take the pass at the end of the line -----
        if (pass_last && !card_full) begin
            if (p_pass == 3'd0) begin
                //----- pass 0: the card's slot A (the decision to keep or drop is made here) -----
                queue_out <= queue_out + 5'd1;                   //the triangle queue: the next triangle comes up
                if (keep) begin
                    card_main <= new_card[463:0];          //(bits 464 - 511: "The card's texture bits" above)
                    collect_keep <= 1'b1;
                    if (!p_smooth && !p_textured) begin          //flat and plain: written now
                        card_full <= 1'b1;
                        card_full_c <= 4'b1111;
                        four_bursts <= 1'b0;
                        burst <= 2'd0;  wrote_second <= 1'b0;  handed <= 1'b0;
                        //its first half goes to DDR3 first: card n at cards start + n x 8 bursts
                        card_addr <= cards_area + {cards_made, 3'b000};
                        card_req <= 1'b1;
                        //and binning hears about it at the same time
                        card_number <= cards_made;
                        card_valid <= 1'b1;
                        cards_made <= cards_made + 1'b1;
                    end
                end else begin
                    collect_keep <= 1'b0;
                    if (p_flat)                        dropped_flat <= dropped_flat + 1;
                    else if (p_back_hidden)            dropped_back <= dropped_back + 1;
                    else if (p_misses)                 dropped_off_screen <= dropped_off_screen + 1;
                    else                               overflow <= 1'b1;            //no card numbers left
                end
            end else if (p_pass == 3'd1 || p_pass == 3'd2 || p_pass == 3'd3) begin
                //----- passes 1 - 3: colour channels 0 - 2: into slot B ("The card's texture bits and slot B" above) -----
            end else if (p_pass == 3'd4) begin
                //----- pass 4: the last channel (alpha): slot B's colour planes are complete -----
                //(the planes themselves go into slot B in "The card's texture bits and slot B" above)
                if (collect_keep) begin
                    if (!collect_textured) begin                 //smooth and plain: the card is written now (4 bursts)
                        card_full <= 1'b1;
                        card_full_c <= 4'b1111;
                        four_bursts <= 1'b1;
                        burst <= 2'd0;  wrote_second <= 1'b0;  handed <= 1'b0;
                        card_addr <= cards_area + {cards_made, 3'b000};
                        card_req <= 1'b1;
                        card_number <= cards_made;
                        card_valid <= 1'b1;
                        cards_made <= cards_made + 1'b1;
                    end
                end
            end else if (p_pass == 3'd5) begin
                //----- pass 5 (textures): the U plane (into slot B, above); was it too steep? -----
                steep_u <= p_steep;
            end else if (collect_keep) begin
                //----- pass 6 (textures): the V plane: both planes into the card, and it is written now (4 bursts) -----
                //(a flat textured triangle has no colour planes: slot B's first 384 bits are 0)
                //(the planes, the shift and "too steep" go into the card in "The card's texture bits" above)
                card_full <= 1'b1;
                card_full_c <= 4'b1111;
                four_bursts <= 1'b1;
                burst <= 2'd0;  wrote_second <= 1'b0;  handed <= 1'b0;
                card_addr <= cards_area + {cards_made, 3'b000};
                card_req <= 1'b1;
                card_number <= cards_made;
                card_valid <= 1'b1;
                cards_made <= cards_made + 1'b1;
            end
        end

        //the card's bursts: slot A's two; then, for a smooth triangle, slot B's two. "burst" = the one being offered
        //(each burst goes into the write queue: taken on a clock with room)
        if (card_full && card_req && queue_room) begin
            if (burst == (four_bursts ? 2'd3 : 2'd1)) begin  //that was the last one
                wrote_second <= 1'b1;
                card_req <= 1'b0;
            end else begin                                  //offer the next one
                card_addr <= card_addr + 25'd1;
                burst <= burst + 1'b1;
            end
        end
        //binning takes the number + box
        if (card_valid && card_ready) begin
            card_valid <= 1'b0;
            handed <= 1'b1;
        end
        if (card_done) begin card_full <= 1'b0;  card_full_c <= 4'b0000; end
    end
end

//===== The write queue: the card station's bursts in, the memory door's requests out =====
wire [24:0] queue_addr;
card_write_queue writes_out (
    .clk(clk), .reset(reset), .flush(frame_ending),
    .in_valid(card_req), .in_addr(card_addr), .in_data(card_data), .room(queue_room),
    .out_req(mem_req), .out_addr(queue_addr), .out_data(mem_wr_data), .out_grant(mem_grant),
    .empty(queue_empty)
);
//(addresses count 8 per burst)
assign mem_addr = {1'b0, queue_addr, 3'b000};

endmodule

// card_write_queue (2026-12-11): the cards' bursts wait here on their way to the GPU's memory door.
// The places are LUT memory (16 bursts of 256 data bits + a 25-bit burst address). A burst goes in on a clock with
// "room"; the door takes the oldest one on a clock with out_req and out_grant.
// RUNS: it starts asking once START bursts wait, or while flush = 1 (the frame is ending), and then keeps asking until
// it is empty. Every signal to the outside comes from a register (room, out_req, empty) or from the LUT memory read
// at a register's address (out_addr, out_data): the door's grant only moves two counters here.
module card_write_queue #(
    //16 places
    parameter PLACE_BITS = 4,
    //bursts waiting before a run starts
    parameter START = 8
) (
    input wire clk,
    input wire reset,
    input wire flush,
    //bursts in
    input wire in_valid,
    input wire [24:0] in_addr,
    input wire [255:0] in_data,
    output reg room,
    //bursts out
    output reg out_req,
    output wire [24:0] out_addr,
    output wire [255:0] out_data,
    input wire out_grant,
    output reg empty
);

localparam PLACES = 1 << PLACE_BITS;

//the places: {address, data}
reg [280:0] places [0:PLACES-1] /* synthesis syn_ramstyle = "distributed_ram" */;
reg [PLACE_BITS-1:0] write_at;
reg [PLACE_BITS-1:0] read_at;
//bursts waiting (0 .. PLACES)
reg [PLACE_BITS:0] waiting;

wire put = in_valid && room;
wire take = out_req && out_grant;
wire [PLACE_BITS:0] waiting_next = waiting + put - take;
//a run goes on until the queue is empty
wire asking_next = (waiting_next != 0) && (out_req || waiting_next >= START || flush);

always @(posedge clk) begin
    if (put) places[write_at] <= {in_addr, in_data};
end
assign {out_addr, out_data} = places[read_at];

always @(posedge clk) begin
    if (reset) begin
        write_at <= 0;
        read_at <= 0;
        waiting <= 0;
        room <= 1'b1;
        out_req <= 1'b0;
        empty <= 1'b1;
    end else begin
        if (put) write_at <= write_at + 1'b1;
        if (take) read_at <= read_at + 1'b1;
        waiting <= waiting_next;
        room <= (waiting_next != PLACES);
        out_req <= asking_next;
        empty <= (waiting_next == 0);
    end
end

endmodule
