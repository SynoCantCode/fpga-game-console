// clipper.v  (2026-11-18)
// CLIPPING: cuts a triangle along the near limit and the four side limits, so the part of it that can be drawn is
// drawn (before: a triangle with one corner too close, or too far off the screen, was dropped whole: walking up to
// a wall made the wall vanish). The model is test/clip/clip_model.py (clip_triangle_5): this part gives the same
// numbers, bit for bit (test/clipper_tb.v + test/clipper_check.py).
//
// WHERE IT SITS: beside projection.v's collector. Projection hands it a triangle in CAMERA SPACE with its LIT colours
// (3 corners: X, Y, Z, colour, u, v); it hands back 0 or more triangles, one corner at a time, which projection puts
// through its own line again for the divide by distance. A triangle that needs no cutting can be handed in too (it
// then comes out as it is): projection does that for the triangles that were behind a cut one in its line, so the
// order of the triangles stays.
//
// THE FIVE LIMITS ("planes"), one after the other. A corner is on the good side of a plane when its distance d >= 0:
//     0 near    d = Z - near
//     1 left    d = kz + X      2 right   d = kz - X      3, 4 the same with Y        kz = (side_k x Z) >> 16
// (side_k: how far off the screen a corner may be, as X / Z, Q16.16: from the zoom, see clip_model.side_limit_k.)
// ONE PLANE'S CUT: walk round the shape's corners. A corner on the good side is kept. An edge that crosses the plane
// gets a NEW corner on the plane:  t = d_A / (d_A - d_B)  (A = the end on the good side, B = the other), and
//     new = A + (B - A) x t     for X, Y, Z, u, v and the 4 colour channels (on the near plane Z = near exactly).
// After the 5 planes: a corner equal to the one before it is taken out, and the shape (3 or more corners) goes out as
// a FAN of triangles: (c0, c1, c2), (c0, c2, c3), ...
//
// HOW IT IS BUILT: small, not fast. A cut triangle is rare, and the chip is nearly full, so this is a little machine
// that does ONE thing a clock with ONE of each part, not an assembly line:
//   - the corners wait in LUT memories: the triangles handed in ("the queue", 16 corners) and the new corners
//     ("the pool", 16 corners). The shape being cut is only a LIST of corner numbers (which memory, which place),
//     so keeping a corner costs nothing: its number is copied.
//   - ONE word of a corner is read a clock (X, Y, Z, u, v or one colour channel), into "wa" or "wb".
//   - ONE multiplier (24 x 33 bits: one DSP block). A wide number goes through it in two halves, the top half first,
//     on two clocks; then the two products are added (psum).
//   - ONE divider for 1 / d: two bits of the answer a clock (19 clocks). The model wants r = 2^71 / m rounded down
//     exactly; the reciprocal unit (reciprocal.v, Newton's method) is close but not exact, so it is not used here.
//   - a new corner's 9 words go through the multiplier one behind the other, a word every 2 clocks.
// WHAT IT COSTS IN CLOCKS (test/clipper_tb.v with -DNO_WAITS): a triangle cut by the near plane only about 400;
// the worst seen in 60,000 random triangles about 1,300 (5 or 6 triangles out); a triangle that is only passing
// through (not cut) about 40. Where they go: the divider 20 a new corner, its 9 words 26, a side plane's check 9 a
// corner. Two ways to make it faster if a scene ever needs it (not built): keep each corner's four side answers
// instead of working kz out again for every plane; a second multiplier so a wide number goes through in one clock.
//
// THE NUMBERS (as clip_model.py): X, Y, Z 40 bits signed Q16.16; colour 4 x 8 bits; u, v 32 bits signed; a distance
// 44 bits signed; t as T = t x 2^32 (32 bits). side_k is under 2^21 (the zoom is at least 43), Z under 2^36.
// A shape may grow to 16 corners and 16 new corners may be made (the model's worst case in 200,000 triangles: 8 and
// 10); a triangle that would need more is dropped and counted in "overflowed" (it never happened in any test).

module clipper (
    input wire clk,
    input wire reset,

    //===== Settings =====
    input wire [31:0] near,                  //the near limit, Q16.16
    input wire [20:0] side_k,                //the side limits: X / Z and Y / Z at the most, Q16.16

    //===== Triangles in (from projection's collector), a corner at a time =====
    //A corner is written into the place "in_slot" of the next free triangle; nothing is kept until "in_commit" (with
    //or after the third corner): then the three corners written last are a triangle in the queue.
    input wire in_write,
    input wire [1:0] in_slot,                //which corner of its triangle (0, 1, 2)
    input wire [215:0] in_corner,            //{v, u, colour, Z, Y, X}
    input wire in_commit,
    input wire in_cut,                       //1 = cut it; 0 = it comes out as it is
    input wire [15:0] in_meta,               //what rides along with the triangle, untouched (switches, texture slot ...;
                                             //  16 bits since 2026-11-19: the blend mode rides too)

    //===== Triangles out, a corner at a time (to the front of projection's line) =====
    output reg oc_valid,
    input wire oc_take,
    output reg [1:0] oc_tag,                 //which corner of its triangle (0, 1, 2)
    output reg signed [39:0] oc_x, oc_y, oc_z,
    output reg [31:0] oc_colour,
    output reg [31:0] oc_u, oc_v,
    output reg [15:0] oc_meta,

    output wire idle,                        //no triangle in the queue or being worked on
    output reg [15:0] overflowed             //triangles dropped because the shape grew past 16 corners (never seen)
);

//===== THE QUEUE: the triangles handed in, 16 corners =====
reg [215:0] queue [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
reg [16:0] queue_meta [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;   //{cut, meta}, at the triangle's first place
reg [3:0] q_write;                       //the next free triangle's first place
reg [3:0] q_read;                        //the first place of the triangle being worked on
reg [2:0] q_count;                       //triangles in the queue
wire [3:0] q_write_at = q_write + {2'd0, in_slot};
always @(posedge clk) begin
    if (in_write) queue[q_write_at] <= in_corner;
    if (in_commit) queue_meta[q_write] <= {in_cut, in_meta};
end

//===== THE POOL: the new corners, 16, each of its 9 words in its own memory (a word is written as it is worked out) =====
reg [39:0] pool_x [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
reg [39:0] pool_y [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
reg [39:0] pool_z [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
reg [31:0] pool_u [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
reg [31:0] pool_v [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
reg [7:0] pool_a [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;        //the colour's 4 channels: 0xAARRGGBB
reg [7:0] pool_r [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
reg [7:0] pool_g [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
reg [7:0] pool_b [0:15] /* synthesis syn_ramstyle = "distributed_ram" */;
reg [4:0] pool_next;                     //the next free place (16 = full)

//===== THE SHAPE: a list of corner numbers. A number: bit 4 = 1 the pool, 0 the queue; bits 3 - 0 the place =====
//Two lists of 16 (list_bank says which one is the shape now; a cut writes the other one, then they swap).
reg [4:0] list [0:31];
reg list_bank;
reg [4:0] count;                         //corners in the shape
reg [4:0] count_new;                     //corners written to the other list so far
reg [15:0] good;                         //good[i] = corner i of the shape is on the good side of this plane
reg good_now, good_next;                 //the walk: good[] of this corner and of the next one (read a clock ahead)

//===== READING ONE WORD of a corner: which corner (fetch_corner), which word (fetch_word) -> word_now =====
localparam [3:0] W_X = 4'd0, W_Y = 4'd1, W_Z = 4'd2, W_U = 4'd3, W_V = 4'd4, W_A = 4'd5, W_R = 4'd6, W_G = 4'd7, W_B = 4'd8;
reg [4:0] fetch_corner;
reg [3:0] fetch_word;
reg fetch_near;                          //1 = the word is "near" itself (a new corner's Z on the near plane)
wire [215:0] queue_now = queue[fetch_corner[3:0]];
//(X, Y, Z keep their sign; so do u and v; a colour channel is 0 .. 255)
function signed [39:0] word_of(input [3:0] which, input [39:0] x, input [39:0] y, input [39:0] z,
                               input [31:0] u, input [31:0] v, input [31:0] c);
    case (which)
        W_X: word_of = x;
        W_Y: word_of = y;
        W_Z: word_of = z;
        W_U: word_of = {{8{u[31]}}, u};
        W_V: word_of = {{8{v[31]}}, v};
        W_A: word_of = {32'd0, c[31:24]};
        W_R: word_of = {32'd0, c[23:16]};
        W_G: word_of = {32'd0, c[15:8]};
        default: word_of = {32'd0, c[7:0]};
    endcase
endfunction
wire signed [39:0] queue_word = word_of(fetch_word, queue_now[39:0], queue_now[79:40], queue_now[119:80],
                                        queue_now[183:152], queue_now[215:184], queue_now[151:120]);
wire [3:0] pool_at = fetch_corner[3:0];
wire signed [39:0] pool_word = word_of(fetch_word, pool_x[pool_at], pool_y[pool_at], pool_z[pool_at],
                                       pool_u[pool_at], pool_v[pool_at],
                                       {pool_a[pool_at], pool_r[pool_at], pool_g[pool_at], pool_b[pool_at]});
wire signed [39:0] word_now = fetch_near ? $signed({8'd0, near}) : fetch_corner[4] ? pool_word : queue_word;
reg signed [39:0] wa, wb;                //the two words being worked on (A's and B's)

//===== THE MULTIPLIER: wide (45 bits signed) x narrow (32 bits), the wide one in two halves =====
//   wide = top x 2^23 + bottom   (bottom: 23 bits, never negative; top: the rest, with the sign)
//   clock 1: product <= top x narrow      clock 2: product_top <= that (+ a rounding number); product <= bottom x narrow
//   clock 3: psum <= product_top x 2^23 + product
reg signed [44:0] wide;
reg [31:0] narrow;
reg bottom_half;                         //which half goes through the multiplier this clock (set by the steps below)
wire signed [23:0] wide_half = bottom_half ? $signed({1'b0, wide[22:0]}) : $signed({{2{wide[44]}}, wide[44:23]});
// (2026-11-20) THE MULTIPLIER BLOCK IN ITS PLAIN FORM: both operands on KEPT wires.
// What Gowin built before (written as "wide_half * narrow_signed" straight from the registers): one MULT27X36
// (clip/n830_s) with the "narrow" register packed INTO the block as its B register (fed with narrow's NEXT value,
// on the steps' load condition as its enable) and the product register on an enable tied to 1: two registers of
// one block on two different enable pins, one of them the constant VCC. Of the GPU's 137 multiplier blocks it was
// the ONLY one built that way (the others have every register on VCC, or every register on real enable nets).
// Why it is changed: on the board, the multiplier block that place-and-route put right beside this one gave wrong
// numbers, more than once (projection's distance multiply; after that was rewritten, the light unit's green
// multiply), while Gowin's netlist simulated right. This change is the test of that.
// What Gowin builds now: "narrow" is a register in plain logic (the kept wire is its output); the block has
// only its product register (enable VCC, as before), nothing else packed into it.
// The numbers are the same as before on every clock; only what Gowin builds changes.
wire [31:0] narrow_kept /* synthesis syn_keep = 1 */;
assign narrow_kept = narrow;
wire signed [32:0] narrow_signed = {1'b0, narrow_kept};
wire signed [23:0] wide_kept /* synthesis syn_keep = 1 */;
assign wide_kept = wide_half;
reg signed [56:0] product;
reg signed [56:0] product_top;
reg [8:0] round_top;                     //what is added as the top product moves over (the sum's rounding: see the uses)
reg signed [80:0] psum;
always @(posedge clk) begin
    product <= wide_kept * narrow_signed;       //(the block: 24 x 33 bits, kept wires)
    product_top <= product + $signed({48'd0, round_top});
    psum <= (product_top <<< 23) + product;
end

//===== THE STEPS =====
localparam [5:0] IDLE = 6'd0, START_0 = 6'd1, START_1 = 6'd2,
                 PLANE_0 = 6'd3, PLANE_1 = 6'd4, PLANE_2 = 6'd5, PLANE_3 = 6'd6, NEXT_PLANE = 6'd7,
                 DIST_1 = 6'd8, DIST_NEAR = 6'd9, DIST_2 = 6'd10, DIST_3 = 6'd11, DIST_4 = 6'd12, DIST_5 = 6'd13,
                 DIST_6 = 6'd14,
                 WALK_A = 6'd15, WALK_0 = 6'd16, WALK_1 = 6'd17, WALK_2 = 6'd18, WALK_3 = 6'd19,
                 CUT_0 = 6'd20, CUT_1 = 6'd21, CUT_2 = 6'd22, CUT_3 = 6'd23, CUT_4 = 6'd24, CUT_5 = 6'd25,
                 CUT_6 = 6'd26, CUT_7 = 6'd27, CUT_8 = 6'd28, CUT_9 = 6'd29, CUT_10 = 6'd30, CUT_11 = 6'd31,
                 CUT_12 = 6'd32, CUT_13 = 6'd33, LERP = 6'd34, LERP_END = 6'd35,
                 SAME_0 = 6'd36, SAME_1 = 6'd37, SAME_2 = 6'd38, SAME_3 = 6'd39, SAME_4 = 6'd40, SAME_5 = 6'd41,
                 SAME_6 = 6'd42, SAME_7 = 6'd43,
                 FAN_0 = 6'd44, FAN_1 = 6'd45, FAN_2 = 6'd46, FAN_3 = 6'd47, FAN_4 = 6'd48,
                 DONE = 6'd49, TOO_MANY = 6'd50;
reg [5:0] step;
reg [5:0] back_to;                       //where the distance steps (DIST_...) go when they are done
reg [2:0] plane;                         //0 near, 1 left, 2 right, 3, 4 the same with Y
reg [4:0] at;                            //which corner of the shape
reg cut_made;                            //a new corner was made for this triangle
reg any_good, any_bad;
reg tri_cut;                             //this triangle is to be cut (0: it goes out as it is)
reg [15:0] tri_meta;
reg [4:0] corner_now, corner_next;       //the walk: this corner's number and the next one's
reg [4:0] corner_a, corner_b;            //a cut: the end on the good side, the end on the other side
reg signed [43:0] distance;              //the distance steps' answer
reg signed [43:0] distance_a;
reg [43:0] edge_n, edge_d;               //t = n / d: both shifted up until d's top bit is bit 43
reg [31:0] t_32;                         //T = t x 2^32
reg [62:0] t_top;                        //n x (the top half of r), kept while n x (the bottom half) is worked out
reg [80:0] t_sum;
reg [4:0] lerp_at;                       //the clock of the 26 a new corner's words take
reg [3:0] same_word;
reg [4:0] fan_at;                        //the fan: triangle (corner 0, fan_at, fan_at + 1)
reg [1:0] fan_corner;
reg signed [39:0] base_1, base_2;        //A's word, waiting for its product
reg signed [40:0] lerp_out;              //a new corner's word

//the next corner round the shape (after the last comes the first)
wire [4:0] at_next = (at + 5'd1 == count) ? 5'd0 : at + 5'd1;
wire at_last = (at + 5'd1 == count);

//===== THE DIVIDER: r = 2^71 / m rounded down (m = d's top 36 bits: between 2^35 and 2^36), 2 bits a clock =====
//rest starts as 2^33 (2^71 = 2^33 x 4^19); each clock: rest x 4, less 0, 1, 2 or 3 times m (the most that fits);
//that count is the next 2 bits of the answer. 19 clocks.
reg [35:0] div_m;
reg [37:0] div_m3;                       //3 x m
reg [35:0] div_rest;
reg [37:0] div_answer;
reg [4:0] div_count;
wire [38:0] rest_4 = {1'b0, div_rest, 2'b00};
wire signed [39:0] less_1 = $signed({1'b0, rest_4}) - $signed({4'd0, div_m});
wire signed [39:0] less_2 = $signed({1'b0, rest_4}) - $signed({3'd0, div_m, 1'b0});
wire signed [39:0] less_3 = $signed({1'b0, rest_4}) - $signed({2'd0, div_m3});
wire [35:0] reciprocal_r = div_answer[36] ? 36'hF_FFFF_FFFF : div_answer[35:0];      //held to 2^36 - 1 (m = 2^35 exactly)

//the distance steps' sum for a side plane: kz + or - the corner's X or Y
wire signed [43:0] kz = $signed({3'd0, psum[56:16]});
wire signed [43:0] side_distance = plane[0] ? kz + $signed({{4{wb[39]}}, wb}) : kz - $signed({{4{wb[39]}}, wb});
wire [33:0] t_whole = t_sum[80:47];      //T before it is held to 2^32 - 1

assign idle = (q_count == 3'd0) && (step == IDLE) && !oc_valid;

always @(posedge clk) begin
    if (reset) begin
        step <= IDLE;
        q_write <= 4'd0;
        q_read <= 4'd0;
        q_count <= 3'd0;
        oc_valid <= 1'b0;
        overflowed <= 16'd0;
        bottom_half <= 1'b0;
        round_top <= 9'd0;
    end else begin
        //----- the queue's counts -----
        if (in_commit) q_write <= q_write + 4'd3;
        if (in_commit && !(step == DONE)) q_count <= q_count + 3'd1;
        if (!in_commit && step == DONE) q_count <= q_count - 3'd1;

        //(set again by the steps that use the multiplier's bottom half or a rounding number)
        bottom_half <= 1'b0;
        round_top <= 9'd0;

        case (step)
        //===== a triangle waits in the queue: its three corners become the shape =====
        IDLE: if (q_count != 3'd0) begin
            {tri_cut, tri_meta} <= queue_meta[q_read];
            list_bank <= 1'b0;
            at <= 5'd0;
            pool_next <= 5'd0;
            cut_made <= 1'b0;
            plane <= 3'd0;
            step <= START_0;
        end
        START_0: begin
            list[{1'b0, at[3:0]}] <= {1'b0, q_read + at[3:0]};
            at <= at + 5'd1;
            if (at == 5'd2) step <= START_1;
        end
        START_1: begin
            count <= 5'd3;
            step <= tri_cut ? PLANE_0 : FAN_0;
        end

        //===== ONE PLANE, first round: which corners are on its good side? =====
        PLANE_0: begin
            at <= 5'd0;
            any_good <= 1'b0;
            any_bad <= 1'b0;
            step <= PLANE_1;
        end
        PLANE_1: begin
            fetch_corner <= list[{list_bank, at[3:0]}];
            fetch_word <= W_Z;
            fetch_near <= 1'b0;
            back_to <= PLANE_2;
            step <= DIST_1;
        end
        PLANE_2: begin
            good[at[3:0]] <= !distance[43];
            if (distance[43]) any_bad <= 1'b1; else any_good <= 1'b1;
            at <= at + 5'd1;
            step <= at_last ? PLANE_3 : PLANE_1;
        end
        PLANE_3: begin
            at <= 5'd0;
            count_new <= 5'd0;
            if (!any_bad) step <= NEXT_PLANE;            //nothing to cut on this plane
            else if (!any_good) step <= DONE;            //the whole shape is on the bad side: nothing is drawn
            else step <= WALK_A;
        end
        NEXT_PLANE: begin
            plane <= plane + 3'd1;
            if (plane == 3'd4) step <= cut_made ? SAME_0 : FAN_0;
            else step <= PLANE_0;
        end

        //===== THE DISTANCE of the corner "fetch_corner" from this plane -> distance; then on to "back_to" =====
        //(the caller has set fetch_corner, and fetch_word = Z)
        DIST_1: begin
            wa <= word_now;                              //Z
            fetch_word <= (plane == 3'd1 || plane == 3'd2) ? W_X : W_Y;        //planes 1, 2: X; planes 3, 4: Y
            step <= (plane == 3'd0) ? DIST_NEAR : DIST_2;
        end
        DIST_NEAR: begin
            distance <= $signed({{4{wa[39]}}, wa}) - $signed({12'd0, near});
            step <= back_to;
        end
        DIST_2: begin
            wide <= {5'd0, wa};                          //Z (never negative here: the near plane came first)
            narrow <= {11'd0, side_k};
            wb <= word_now;                              //X or Y
            step <= DIST_3;
        end
        DIST_3: begin bottom_half <= 1'b1; step <= DIST_4; end        //(the top half is in the multiplier now)
        DIST_4: step <= DIST_5;                                       //(the bottom half)
        DIST_5: step <= DIST_6;                                       //(psum is loaded on this clock)
        DIST_6: begin
            distance <= side_distance;
            step <= back_to;
        end

        //===== ONE PLANE, second round: walk round the shape, writing the cut shape into the other list =====
        WALK_A: begin
            corner_now <= list[{list_bank, 4'd0}];
            step <= WALK_0;
        end
        WALK_0: begin
            corner_next <= list[{list_bank, at_next[3:0]}];
            good_now <= good[at[3:0]];
            good_next <= good[at_next[3:0]];
            step <= WALK_1;
        end
        WALK_1: begin
            if (good_now) begin                          //a corner on the good side is kept: its number is copied
                list[{!list_bank, count_new[3:0]}] <= corner_now;
                count_new <= count_new + 5'd1;
            end
            if (good_now && count_new == 5'd16) step <= TOO_MANY;
            else if (good_now != good_next) begin        //the edge to the next corner crosses the plane
                corner_a <= good_now ? corner_now : corner_next;
                corner_b <= good_now ? corner_next : corner_now;
                step <= CUT_0;
            end else step <= WALK_2;
        end
        WALK_2: begin
            corner_now <= corner_next;
            at <= at + 5'd1;
            step <= at_last ? WALK_3 : WALK_0;
        end
        WALK_3: begin
            list_bank <= !list_bank;
            count <= count_new;
            step <= (count_new < 5'd3) ? DONE : NEXT_PLANE;
        end

        //===== A NEW CORNER on the edge corner_a (good side) -> corner_b =====
        CUT_0: begin
            if (pool_next == 5'd16 || count_new == 5'd16) step <= TOO_MANY;
            else begin
                fetch_corner <= corner_a;  fetch_word <= W_Z;  fetch_near <= 1'b0;
                back_to <= CUT_1;
                step <= DIST_1;
            end
        end
        CUT_1: begin
            distance_a <= distance;
            fetch_corner <= corner_b;  fetch_word <= W_Z;
            back_to <= CUT_2;
            step <= DIST_1;
        end
        CUT_2: begin                                     //t = n / d:  n = A's distance, d = A's - B's (1 or more)
            edge_n <= distance_a;
            edge_d <= distance_a - distance;
            step <= CUT_3;
        end
        CUT_3: begin                                     //both shifted up until d's top bit is at the top
            if (edge_d[43:36] == 8'd0) begin
                edge_d <= {edge_d[35:0], 8'd0};
                edge_n <= {edge_n[35:0], 8'd0};
            end else if (!edge_d[43]) begin
                edge_d <= {edge_d[42:0], 1'b0};
                edge_n <= {edge_n[42:0], 1'b0};
            end else begin
                div_m <= edge_d[43:8];
                div_m3 <= {2'd0, edge_d[43:8]} + {1'b0, edge_d[43:8], 1'b0};
                div_rest <= 36'h2_0000_0000;             //2^33
                div_count <= 5'd0;
                step <= CUT_4;
            end
        end
        CUT_4: begin                                     //the divider's 19 clocks
            if (!less_3[39])      begin div_rest <= less_3[35:0]; div_answer <= {div_answer[35:0], 2'd3}; end
            else if (!less_2[39]) begin div_rest <= less_2[35:0]; div_answer <= {div_answer[35:0], 2'd2}; end
            else if (!less_1[39]) begin div_rest <= less_1[35:0]; div_answer <= {div_answer[35:0], 2'd1}; end
            else                  begin div_rest <= rest_4[35:0]; div_answer <= {div_answer[35:0], 2'd0}; end
            div_count <= div_count + 5'd1;
            if (div_count == 5'd18) step <= CUT_5;
        end
        //T = (n x r + 2^46) >> 47. r is 36 bits: too wide for the multiplier, so in two halves of 18 bits:
        //n x r = (n x top) x 2^18 + n x bottom. The 2^46 goes in as 2^28 on (n x top): 32 on its top product.
        CUT_5: begin
            wide <= {1'b0, edge_n};
            narrow <= {14'd0, reciprocal_r[35:18]};
            step <= CUT_6;
        end
        CUT_6: begin bottom_half <= 1'b1; round_top <= 9'd32; step <= CUT_7; end
        CUT_7: step <= CUT_8;
        CUT_8: begin
            narrow <= {14'd0, reciprocal_r[17:0]};       //(psum = n x top + 2^28 is loaded on this clock)
            step <= CUT_9;
        end
        CUT_9: begin
            t_top <= psum[62:0];
            bottom_half <= 1'b1;
            step <= CUT_10;
        end
        CUT_10: step <= CUT_11;
        CUT_11: step <= CUT_12;                          //(psum = n x bottom is loaded on this clock)
        CUT_12: begin
            t_sum <= psum + $signed({1'b0, t_top, 18'd0});
            step <= CUT_13;
        end
        CUT_13: begin
            t_32 <= (t_whole > 34'h0_FFFF_FFFF) ? 32'hFFFF_FFFF : t_whole[31:0];
            lerp_at <= 5'd0;
            step <= LERP;
        end
        //===== The new corner's 9 words: word = A + (((B - A) x T + 2^31) >> 32), one behind the other =====
        //For word number c (0 .. 8), on the clock lerp_at =
        //   2c      ask for A's word          2c + 1  wa <= it; ask for B's       2c + 2  wb <= it
        //   2c + 3  wide <= wb - wa; base_1 <= wa                                 2c + 4  product <= top half x T
        //   2c + 5  product_top <= that + 256 (the 2^31); product <= bottom half x T; base_2 <= base_1
        //   2c + 6  psum                      2c + 7  lerp_out <= base_2 + (psum >> 32)
        //   2c + 8  the word is written into the pool
        LERP: begin
            narrow <= t_32;
            if (!lerp_at[0]) begin                       //even clocks
                fetch_corner <= corner_a;
                fetch_word <= lerp_at[4:1];
                fetch_near <= (plane == 3'd0) && (lerp_at[4:1] == W_Z);      //on the near plane the new Z is near
                wb <= word_now;
            end else begin                               //odd clocks
                fetch_corner <= corner_b;
                wa <= word_now;
                wide <= {{5{wb[39]}}, wb} - {{5{wa[39]}}, wa};
                base_1 <= wa;
                base_2 <= base_1;
                lerp_out <= {base_2[39], base_2} + psum[72:32];
            end
            bottom_half <= !lerp_at[0];                  //(the bottom half is in the multiplier on the odd clocks)
            round_top <= 9'd256;
            lerp_at <= lerp_at + 5'd1;
            if (lerp_at == 5'd24) step <= LERP_END;
        end
        LERP_END: begin                                  //the new corner joins the shape
            list[{!list_bank, count_new[3:0]}] <= {1'b1, pool_next[3:0]};
            count_new <= count_new + 5'd1;
            pool_next <= pool_next + 5'd1;
            cut_made <= 1'b1;
            step <= WALK_2;
        end

        //===== AFTER THE 5 PLANES: a corner equal to the one before it (round the shape) is taken out =====
        SAME_0: begin
            corner_next <= list[{list_bank, count[3:0] - 4'd1}];      //(here: the corner BEFORE the one looked at)
            at <= 5'd0;
            count_new <= 5'd0;
            step <= SAME_1;
        end
        SAME_1: begin
            corner_now <= list[{list_bank, at[3:0]}];
            same_word <= 4'd0;
            step <= SAME_2;
        end
        SAME_2: begin
            fetch_corner <= corner_now;  fetch_word <= same_word;  fetch_near <= 1'b0;
            step <= SAME_3;
        end
        SAME_3: begin
            wa <= word_now;
            fetch_corner <= corner_next;
            step <= SAME_4;
        end
        SAME_4: begin
            wb <= word_now;
            step <= SAME_5;
        end
        SAME_5: begin
            if (wa != wb) begin                          //different: the corner stays
                list[{!list_bank, count_new[3:0]}] <= corner_now;
                count_new <= count_new + 5'd1;
                step <= SAME_6;
            end else if (same_word == W_B) step <= SAME_6;            //all 9 words equal: it is left out
            else begin
                same_word <= same_word + 4'd1;
                step <= SAME_2;
            end
        end
        SAME_6: begin
            corner_next <= corner_now;
            at <= at + 5'd1;
            step <= at_last ? SAME_7 : SAME_1;
        end
        SAME_7: begin
            list_bank <= !list_bank;
            count <= count_new;
            step <= (count_new < 5'd3) ? DONE : FAN_0;
        end

        //===== THE SHAPE GOES OUT as a fan of triangles: (corner 0, corner k, corner k + 1) =====
        FAN_0: begin
            fan_at <= 5'd1;
            fan_corner <= 2'd0;
            step <= FAN_1;
        end
        FAN_1: begin
            fetch_corner <= list[{list_bank, (fan_corner == 2'd0) ? 4'd0 : (fan_corner == 2'd1) ? fan_at[3:0] : fan_at[3:0] + 4'd1}];
            fetch_word <= W_X;
            fetch_near <= 1'b0;
            step <= FAN_2;
        end
        FAN_2: begin                                     //the corner's 9 words, a clock each
            case (fetch_word)
                W_X: oc_x <= word_now;
                W_Y: oc_y <= word_now;
                W_Z: oc_z <= word_now;
                W_U: oc_u <= word_now[31:0];
                W_V: oc_v <= word_now[31:0];
                W_A: oc_colour[31:24] <= word_now[7:0];
                W_R: oc_colour[23:16] <= word_now[7:0];
                W_G: oc_colour[15:8] <= word_now[7:0];
                default: oc_colour[7:0] <= word_now[7:0];
            endcase
            fetch_word <= fetch_word + 4'd1;
            if (fetch_word == W_B) step <= FAN_3;
        end
        FAN_3: begin
            oc_valid <= 1'b1;
            oc_tag <= fan_corner;
            oc_meta <= tri_meta;
            step <= FAN_4;
        end
        FAN_4: if (oc_take) begin                        //projection has taken the corner
            oc_valid <= 1'b0;
            fan_corner <= (fan_corner == 2'd2) ? 2'd0 : fan_corner + 2'd1;
            if (fan_corner == 2'd2) begin
                fan_at <= fan_at + 5'd1;
                step <= (fan_at + 5'd2 == count) ? DONE : FAN_1;
            end else step <= FAN_1;
        end

        TOO_MANY: begin
            overflowed <= overflowed + 16'd1;
            step <= DONE;
        end
        DONE: begin                                      //the triangle leaves the queue
            q_read <= q_read + 4'd3;
            step <= IDLE;
        end
        default: step <= IDLE;
        endcase
    end
end

//===== A new corner's word is written into the pool: word c on the clock lerp_at = 2c + 8 (8, 10 .. 24) =====
wire lerp_write = (step == LERP) && !lerp_at[0] && lerp_at >= 5'd8;
wire [3:0] lerp_word = lerp_at[4:1] - 4'd4;
always @(posedge clk) begin
    if (lerp_write) begin
        case (lerp_word)
            W_X: pool_x[pool_next[3:0]] <= lerp_out[39:0];
            W_Y: pool_y[pool_next[3:0]] <= lerp_out[39:0];
            W_Z: pool_z[pool_next[3:0]] <= lerp_out[39:0];
            W_U: pool_u[pool_next[3:0]] <= lerp_out[31:0];
            W_V: pool_v[pool_next[3:0]] <= lerp_out[31:0];
            W_A: pool_a[pool_next[3:0]] <= lerp_out[7:0];
            W_R: pool_r[pool_next[3:0]] <= lerp_out[7:0];
            W_G: pool_g[pool_next[3:0]] <= lerp_out[7:0];
            default: pool_b[pool_next[3:0]] <= lerp_out[7:0];
        endcase
    end
end

endmodule
