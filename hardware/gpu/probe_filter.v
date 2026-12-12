// probe_filter.v (textures step 6, 2026-11-17)
// THE FIRST STAGE OF THE TEXTURE CACHE'S PROBE: for each textured quad, WHICH BLOCKS MUST THE TAG MEMORY BE ASKED
// ABOUT? The same numbers as test/texture/tex_probe.py's Probe.filter(), which the test compares with bit for bit.
//
// A quad's 16 texels sit in at most 2 block columns (bx0, bx1) and 2 block rows (by0, by1) of its texture's level
// (a block = 4 x 4 texels = one DDR3 burst), so in 1, 2 or 4 blocks:
//     block 0 = (bx0, by0)   always
//     block 1 = (bx1, by0)   only if bx1 is not bx0
//     block 2 = (bx0, by1)   only if by1 is not by0
//     block 3 = (bx1, by1)   only if both
// A block that THE PREVIOUS QUAD also had (same slot, same level, its column among the previous quad's 2 columns and
// its row among the previous quad's 2 rows) needs no question: the previous quad's questions made its tag right.
// (Measured, tex_probe_study.py: this takes the questions from 1.7 - 2.3 a quad down to 0.19 - 0.81, which is what
// lets one tag question a clock keep up with a quad a clock.)
//
// IN:  valid = 1: a quad this clock (one may come EVERY clock; nothing here ever waits)
//      empty = 1 for a clock at the start of a frame: nothing is remembered, the count goes back to 0
//      (not together with valid)
// OUT (2 clocks later), out_valid = 1:
//      out_ask[k] = 1: block k must be asked about;  out_slot, out_level, out_bx0 .. out_by1: the quad's, as they
//      came in (for the line of questions)
//      out_count: the questions asked so far this frame, this quad's included (16 bits, wrapping: it is only ever
//      compared with a count that is at most a queue's length behind)
//
// TWO STATIONS: 1 which blocks are there and not remembered; 2 the count.

module probe_filter (
    input wire clk,
    input wire empty,
    input wire valid,
    input wire [7:0] slot,
    input wire [3:0] level,
    input wire [7:0] bx0, bx1, by0, by1,
    output reg out_valid = 1'b0,
    output reg [3:0] out_ask,
    output reg [7:0] out_slot,
    output reg [3:0] out_level,
    output reg [7:0] out_bx0, out_bx1, out_by0, out_by1,
    output reg [15:0] out_count
);

//===== The previous quad (registers) =====
reg last_real = 1'b0;                    //0 = nothing remembered (power-on, the start of a frame)
reg [7:0] last_slot;
reg [3:0] last_level;
reg [7:0] last_bx0, last_bx1, last_by0, last_by1;

//===== Station 1: the blocks that are there, less the remembered ones =====
wire same_texture = last_real && (slot == last_slot) && (level == last_level);
//(is each of this quad's columns / rows one of the previous quad's?)
wire had_bx0 = (bx0 == last_bx0) || (bx0 == last_bx1);
wire had_bx1 = (bx1 == last_bx0) || (bx1 == last_bx1);
wire had_by0 = (by0 == last_by0) || (by0 == last_by1);
wire had_by1 = (by1 == last_by0) || (by1 == last_by1);
wire two_columns = (bx1 != bx0);
wire two_rows = (by1 != by0);
wire [3:0] there = {two_columns && two_rows, two_rows, two_columns, 1'b1};
wire [3:0] remembered = {4{same_texture}} & {had_bx1 && had_by1, had_bx0 && had_by1, had_bx1 && had_by0, had_bx0 && had_by0};

reg s1_valid = 1'b0;
reg s1_empty = 1'b0;
reg [3:0] s1_ask;
reg [7:0] s1_slot;
reg [3:0] s1_level;
reg [7:0] s1_bx0, s1_bx1, s1_by0, s1_by1;

always @(posedge clk) begin
    s1_valid <= valid;
    s1_empty <= empty;
    s1_ask <= there & ~remembered;
    s1_slot <= slot;  s1_level <= level;
    s1_bx0 <= bx0;  s1_bx1 <= bx1;  s1_by0 <= by0;  s1_by1 <= by1;
    if (empty) begin
        last_real <= 1'b0;
    end else if (valid) begin
        last_real <= 1'b1;
        last_slot <= slot;  last_level <= level;
        last_bx0 <= bx0;  last_bx1 <= bx1;  last_by0 <= by0;  last_by1 <= by1;
    end
end

//===== Station 2: the count of questions so far =====
reg [15:0] count = 16'd0;                //the questions of every quad that has left station 2
wire [2:0] questions = {2'd0, s1_ask[0]} + {2'd0, s1_ask[1]} + {2'd0, s1_ask[2]} + {2'd0, s1_ask[3]};
wire [15:0] with_mine = count + {13'd0, questions};

always @(posedge clk) begin
    out_valid <= s1_valid;
    out_ask <= s1_ask;
    out_slot <= s1_slot;  out_level <= s1_level;
    out_bx0 <= s1_bx0;  out_bx1 <= s1_bx1;  out_by0 <= s1_by0;  out_by1 <= s1_by1;
    out_count <= with_mine;
    if (s1_empty) count <= 16'd0;
    else if (s1_valid) count <= with_mine;
end

endmodule
