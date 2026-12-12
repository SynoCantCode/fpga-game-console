// probe_tags.v (textures step 6, 2026-11-17)
// THE SECOND STAGE OF THE TEXTURE CACHE'S PROBE: THE TAG MEMORY. One QUESTION a clock: "is this block in the cache
// (or already asked for)?" The same answers as test/texture/tex_probe.py's Probe.answer(), which the test compares
// with bit for bit.
//
// THE TAG MEMORY: 1,024 places x 18 bits (one block RAM). A block may sit in exactly one place (cache_address.v);
// the place's tag says which block is there: {slot 8, level 4, by's upper 3, bx's upper 3}. Level 15 never
// exists: it means EMPTY.
//
// A QUESTION (slot, level, bx, by, and its texture's log2w, log2h, start) goes through 4 stations:
//     1, 2   cache_address.v: the block's place, its tag, its DDR3 burst
//     3      READ: the tag memory's place is asked for (a block RAM read takes a clock)
//     4      COMPARE: the tag that came out against the block's tag.
//            The same: "there". Different: "asked for": the block's tag is written into the place on this
//            clock, and the answer says the burst must be fetched.
// OUT, one answer for each question, in order: ans_valid, ans_miss (1 = fetch ans_burst), ans_place (where the
// burst's texels will go).
//
// THE QUESTION RIGHT BEHIND: the question one clock behind reads the tag memory on the very clock station 4 writes
// it. If both are about the SAME PLACE, the chip's block RAM gives no promise about what that read returns (trap
// #3; with COLLISION_JUNK defined, tests only, it returns random junk). So station 4 keeps what it wrote on the
// clock before (place and tag, in registers) and uses that in place of the memory's answer when the place is the
// same. A question two or more clocks behind reads after the write: the memory's own answer is right.
//
// TAKING QUESTIONS: "have" = a question is on the inputs; "take" = it is taken on this clock (the line in front
// moves on). A question is taken whenever "room" = 1 (whoever receives the answers has room for 4 more: the
// stations can't be stopped once a question is in them) and the memory is not being emptied.
//
// EMPTYING (the start of a frame): "empty" = 1 for a clock: every place is written EMPTY, one a clock (1,024
// clocks). No question is taken meanwhile. "empty" must come when no question is in the stations.

module probe_tags (
    input wire clk,
    input wire empty,
    input wire have,
    input wire room,
    output wire take,
    input wire [7:0] slot,
    input wire [3:0] level,
    input wire [7:0] bx, by,
    input wire [3:0] log2w, log2h,
    input wire [24:0] start,
    output reg ans_valid = 1'b0,
    output reg ans_miss,
    output reg [24:0] ans_burst,
    output reg [9:0] ans_place,
    output wire emptying
);

localparam [17:0] EMPTY_TAG = {8'd0, 4'd15, 6'd0};

//===== Emptying: a counter over the 1,024 places =====
reg clearing = 1'b1;                     //(power-on: the memory holds nothing known, so it is emptied first)
reg [9:0] clear_at = 10'd0;
assign emptying = clearing;
always @(posedge clk) begin
    if (empty) begin
        clearing <= 1'b1;
        clear_at <= 10'd0;
    end else if (clearing) begin
        clear_at <= clear_at + 10'd1;
        if (clear_at == 10'd1023) clearing <= 1'b0;
    end
end

assign take = have && room && !clearing && !empty;

//===== Stations 1, 2: the place, the tag, the burst =====
wire [9:0] s2_place;
wire [17:0] s2_tag;
wire [24:0] s2_burst;
cache_address address (
    .clk(clk), .slot(slot), .level(level), .log2w(log2w), .log2h(log2h), .start(start), .bx(bx), .by(by),
    .place(s2_place), .tag(s2_tag), .burst(s2_burst)
);
reg s1_valid = 1'b0, s2_valid = 1'b0;
always @(posedge clk) begin
    s1_valid <= take;
    s2_valid <= s1_valid;
end

//===== The tag memory (block RAM: one place read, one place written, a clock) =====
(* syn_ramstyle = "block_ram" *) reg [17:0] tags [0:1023];
reg [17:0] tag_read;                     //the tag of s2_place, one clock after asking
wire tag_write;
wire [9:0] tag_write_place;
wire [17:0] tag_write_value;
always @(posedge clk) begin
    if (tag_write) tags[tag_write_place] <= tag_write_value;
`ifdef COLLISION_JUNK
    tag_read <= (tag_write && tag_write_place == s2_place) ? $random : tags[s2_place];
`else
    tag_read <= tags[s2_place];
`endif
end

//===== Station 3: READ (the memory is asked above; the question's own numbers move on beside it) =====
reg s3_valid = 1'b0;
reg [9:0] s3_place;
reg [17:0] s3_tag;
reg [24:0] s3_burst;
always @(posedge clk) begin
    s3_valid <= s2_valid;
    s3_place <= s2_place;
    s3_tag <= s2_tag;
    s3_burst <= s2_burst;
end

//===== Station 4: COMPARE, and write the tag if the block is not there =====
reg wrote = 1'b0;                        //what station 4 wrote on the clock before
reg [9:0] wrote_place;
reg [17:0] wrote_tag;
wire [17:0] held = (wrote && wrote_place == s3_place) ? wrote_tag : tag_read;
wire miss = s3_valid && (held != s3_tag);

assign tag_write = clearing || miss;
assign tag_write_place = clearing ? clear_at : s3_place;
assign tag_write_value = clearing ? EMPTY_TAG : s3_tag;

always @(posedge clk) begin
    wrote <= miss;
    wrote_place <= s3_place;
    wrote_tag <= s3_tag;
    ans_valid <= s3_valid;
    ans_miss <= miss;
    ans_burst <= s3_burst;
    ans_place <= s3_place;
end

endmodule
