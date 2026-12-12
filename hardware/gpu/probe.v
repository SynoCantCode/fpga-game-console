// probe.v (textures step 6, 2026-11-17)
// THE TEXTURE CACHE'S PROBE, whole: for every textured quad the raster hands over, find out which 4 x 4-texel
// blocks are not in the cache yet and ask for their DDR3 bursts, long before the quad reaches the texture unit.
// The same numbers as test/texture/tex_probe.py (filter, then answer for each question in order).
//
//   quad ──► probe_filter ──► the quad's COUNT of questions so far (2 clocks later; it rides in the big queue)
//                 │
//                 ▼  only quads that have a question (1 - 4 blocks to ask about)
//            THE LINE (512 places, block RAM): these quads wait here, in order
//                 │
//                 ▼  the quad at the front is taken apart: one question a clock
//            probe_tags ──► for each question, in order: "there", or "fetch this burst into this place"
//
// WHY A LINE: the raster hands over up to a quad every clock and can't be stopped at once; the tag memory answers
// one question a clock; a quad has 0 - 4 questions (0.19 - 0.81 on average, measured). The line takes up the
// bursts of questions. Measured with quads arriving with no gap at all: at most 98 quads waiting. If it still gets
// nearly full (448 of 512), "nearly_full" = 1 asks the raster's walker to pause.
//
// THE LINE'S FRONT is on the block RAM's output register all the time (the read place is the front's place, or the
// one after it on the clock the front is taken), so a new front is there on the very next clock: no clock is lost
// between two quads. A place written on this clock is not read on this clock (trap #3): it counts as "in the
// line" one clock later.
//
// IN:   valid = 1: a quad (slot, level, its block columns bx0, bx1 and rows by0, by1, and its texture's log2w,
//       log2h, start from the slot's description). Not while "empty".
//       empty = 1 for a clock at the start of a frame, when nothing is in the probe: the tags are emptied (1,024
//       clocks; quads may come at once, their questions wait), nothing remembered, the count back to 0.
//       room = 1: whoever takes the answers has room for 5 more.
// OUT:  count_valid, count: 2 clocks after each quad: the questions so far this frame, its own included.
//       ans_valid, ans_miss, ans_burst, ans_place: one answer for each question, in the order asked.
//       nearly_full: the line is nearly full.   idle: nothing is waiting or on its way through.

module probe (
    input wire clk,
    input wire empty,
    input wire valid,
    input wire [7:0] slot,
    input wire [3:0] level,
    input wire [7:0] bx0, bx1, by0, by1,
    input wire [3:0] log2w, log2h,
    input wire [24:0] start,
    input wire room,
    output wire count_valid,
    output wire [15:0] count,
    output wire ans_valid,
    output wire ans_miss,
    output wire [24:0] ans_burst,
    output wire [9:0] ans_place,
    output reg nearly_full = 1'b0,
    output wire idle
);

//===== The filter (2 stations); the texture's description rides beside it =====
wire f_valid;
wire [3:0] f_ask;
wire [7:0] f_slot;
wire [3:0] f_level;
wire [7:0] f_bx0, f_bx1, f_by0, f_by1;
probe_filter filter (
    .clk(clk), .empty(empty), .valid(valid), .slot(slot), .level(level), .bx0(bx0), .bx1(bx1), .by0(by0), .by1(by1),
    .out_valid(f_valid), .out_ask(f_ask), .out_slot(f_slot), .out_level(f_level),
    .out_bx0(f_bx0), .out_bx1(f_bx1), .out_by0(f_by0), .out_by1(f_by1), .out_count(count)
);
assign count_valid = f_valid;
reg [32:0] d1, f_description;            //{start, log2h, log2w}
always @(posedge clk) begin
    d1 <= {start, log2h, log2w};
    f_description <= d1;
end

//===== The line: 512 places x 81 bits (block RAM) =====
wire push = f_valid && (f_ask != 4'd0);
wire [80:0] push_entry = {f_description, f_ask, f_by1, f_by0, f_bx1, f_bx0, f_level, f_slot};

(* syn_ramstyle = "block_ram" *) reg [80:0] line [0:511];
reg [80:0] front;                        //the block RAM's output register: the place read on the clock before
reg [9:0] write_at = 10'd0;              //(one bit more than a place: the two differ by how many are in the line)
reg [9:0] read_at = 10'd0;
reg [9:0] written_before = 10'd0;        //write_at as it was on the clock before
wire pop;
wire [9:0] read_next = pop ? (read_at + 10'd1) : read_at;
wire front_valid = (read_at != written_before);      //the front's place was written before the clock it was read

always @(posedge clk) begin
    if (push) line[write_at[8:0]] <= push_entry;
`ifdef COLLISION_JUNK
    front <= (push && write_at[8:0] == read_next[8:0]) ? {$random, $random, $random} : line[read_next[8:0]];
`else
    front <= line[read_next[8:0]];
`endif
    if (push) write_at <= write_at + 10'd1;
    read_at <= read_next;
    written_before <= write_at;
    nearly_full <= ((write_at - read_at) >= 10'd448);
end

//===== The front quad taken apart: one question a clock =====
wire [3:0] front_ask = front[47:44];
reg started = 1'b0;                      //1 = some of the front's questions have been asked already
reg [3:0] left;                          //  then: the ones still to ask
wire [3:0] todo = started ? left : front_ask;
wire [1:0] pick = todo[0] ? 2'd0 : todo[1] ? 2'd1 : todo[2] ? 2'd2 : 2'd3;       //the lowest one still to ask
wire [3:0] after = todo & ~(4'd1 << pick);
wire emptying;
wire go = room && !emptying && !empty;   //the stations after this one move on
wire ask_now = front_valid && go;
assign pop = ask_now && (after == 4'd0);

//block k = (bx0 or bx1, by0 or by1): bx1 for k = 1, 3; by1 for k = 2, 3
wire [7:0] pick_bx = pick[0] ? front[27:20] : front[19:12];
wire [7:0] pick_by = pick[1] ? front[43:36] : front[35:28];

reg q_have = 1'b0;                       //THE QUESTION on its way into the tag stage
reg [7:0] q_slot;
reg [3:0] q_level;
reg [7:0] q_bx, q_by;
reg [32:0] q_description;

always @(posedge clk) begin
    if (go) begin
        q_have <= front_valid;
        q_slot <= front[7:0];
        q_level <= front[11:8];
        q_bx <= pick_bx;
        q_by <= pick_by;
        q_description <= front[80:48];
    end
    if (ask_now) begin
        started <= (after != 4'd0);
        left <= after;
    end
end

//===== The tag stage =====
wire take;
probe_tags tags (
    .clk(clk), .empty(empty), .have(q_have), .room(room), .take(take),
    .slot(q_slot), .level(q_level), .bx(q_bx), .by(q_by),
    .log2w(q_description[3:0]), .log2h(q_description[7:4]), .start(q_description[32:8]),
    .ans_valid(ans_valid), .ans_miss(ans_miss), .ans_burst(ans_burst), .ans_place(ans_place), .emptying(emptying)
);

//===== Idle: nothing in the filter, the line, the question register or the tag stage =====
reg [5:0] busy_tail = 6'd0;              //1s for 6 clocks after the last thing moved (the stations behind it)
wire moving = valid || f_valid || (write_at != read_at) || q_have;
always @(posedge clk) busy_tail <= {busy_tail[4:0], moving};
assign idle = !moving && (busy_tail == 6'd0);

endmodule
