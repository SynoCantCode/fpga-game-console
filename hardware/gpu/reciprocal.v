// reciprocal.v
// Works out 1 / area using only a table and multiplies (Newton's method), as an assembly line: a new number can go
// in every clock, and its answer comes out LATENCY (11) clocks later.
//
//   1. SHRINK: area = m x 2^p, with m between 1 and 2 (find the highest 1 bit = p; then shift it to the top). Then
//      1 / area = (1 / m) / 2^p.
//   2. FIRST GUESS r0 from a TABLE (reciprocal_table.v, 512 rows, looked up by m's next 9 bits): off by at most
//      1 part in 1,024
//   3. NEWTON, 2 rounds. Each round: d = 1 - m x r (how far off r is), then r = r + r x d
//      (the same as r x (2 - m x r)). Each round squares the error: 1/1,024 -> 1 in a million -> 1 in 10^12,
//      so after 2 rounds the answer is as exact as its 35 bits after the point allow.
//
// Why it's built like this: the multiplies are the expensive part of the chip (DSP blocks). A table instead of a
// computed first guess saves a multiply AND a whole Newton round. And d is always a tiny number (it's the error), so
// only its few meaningful bits get multiplied: r x d is 18 bits wide on one side, which fits one DSP block.
// Round 1 only has to be good to about 20 bits (round 2 squares its error), so its multiplies use short numbers too.
// (Before: a straight-line first guess and 3 full-width rounds = 26 DSP multipliers and 19 stations. Now 4 and 11.)
//
// The stations (at most one multiply or one long add in each, so each is short enough for 100 MHz):
//   1 FIND (the highest 1)  |  2 SHIFT  |  3 TABLE  |  round 1: 4 m x r0, 5 d, 6 r0 x d, 7 r1  |
//   round 2: 8 m x r1, 9 d, 10 r1 x d, 11 r2
// (FIND and SHIFT were one station, SHRINK: finding the top bit of 36 and then shifting by it was too long for one
// clock on the chip)
//
// Numbers are fixed point: "Qa.b" = a bits before the point, b after. m is Q1.35 (1.0 = 2^35), the answer is Q1.35.
// The answer: r (1 / m, between 0.5 and 1, in Q1.35) and p. So 1 / area = r / 2^(35 + p).
// "advance" moves the whole line one station (when it's 0, everything holds still).

module reciprocal (
    input wire clk,
    input wire advance,
    input wire [35:0] area,          //must be > 0 (0 gives a meaningless answer)
    output wire [35:0] r,            //1 / m, Q1.35
    output wire [5:0] p              //area is between 2^p and 2^(p+1)
);

localparam LATENCY = 11;             //(the parts that use this wait alongside for this many stations)

//Where the highest 1 bit is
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
function [5:0] highest_one(input [35:0] v);
    highest_one = top_one({28'd0, v});
endfunction

//p and m ride along every station
reg [5:0]  p_s [1:LATENCY];
reg [35:0] m_s [1:LATENCY];

reg [35:0] area_1;                   //station 1 keeps the area itself; station 2 shifts it

//===== Station 3: the first guess, from the table (the table's answer register is this station) =====
wire [16:0] r0_3;                    //Q0.17
reciprocal_table first_guess (.clk(clk), .enable(advance), .index(m_s[2][34:26]), .value(r0_3));

//===== Round 1 (stations 3 - 6): good to about 20 bits, so short numbers are enough =====
reg [16:0] r0_4, r0_5, r0_6;
reg [42:0] mr_4;                     //m (its top 26 bits, Q1.25) x r0 (Q0.17) = Q1.42
reg signed [17:0] d_5;               //1 - m x r0, in units of 2^-26 (it's tiny: under 2^-9, so 18 bits hold it)
reg signed [35:0] rd_6;              //r0 x d, in units of 2^-43
reg [26:0] r1_7, r1_8, r1_9, r1_10;   //r1, Q1.26

//===== Round 2 (stations 7 - 10): full width =====
//m (Q1.35) x r1 (Q1.26) = Q2.61.
// (2026-11-20, branch split-mult) ONE multiplier block now. Written as "m_s[7] * r1_7" (36 x 27 bits, both never
// negative) it did NOT fit one block: the block's two sides are SIGNED (27 and 36 bits), so it holds 26 x 35 bits of
// numbers that are never negative. Gowin built two blocks (m's bottom 26 bits x r1, m's top 10 bits x r1) added
// together 26 places apart in plain logic, with m's and r1's registers packed into the blocks: the "split multiply"
// form that gave wrong numbers on the board in projection's distance multiply (the same shape, fixed in 2bd8b0d).
// Now, the same way as there: r1's bottom 26 bits x m's bottom 35 bits in one block, both on KEPT wires (no register
// is packed into the block: it holds only its product register, on "advance"). The two top bits' share is plain
// logic (mr_8_top, in units of 2^26):
//   m x r1 = m[34:0] x r1[25:0] + 2^26 x (r1[26] ? m[34:0] : 0) + 2^35 x (m[35] ? r1 : 0)
// The numbers are the same as before on every clock (test/split_mult_equal_tb.v checks the two forms).
wire [34:0] m_low_7 /* synthesis syn_keep = 1 */;
wire [25:0] r1_low_7 /* synthesis syn_keep = 1 */;
assign m_low_7 = m_s[7][34:0];
assign r1_low_7 = r1_7[25:0];
reg [60:0] mr_8_low;                 //r1's bottom 26 bits x m's bottom 35 bits (the block)
// (2026-12-03, timing) station 9 used to add the block's product and the top share AND subtract that from 1, all in
// one tick, between two multiplier blocks: 8 gates in a row, the GPU's worst path (-3 ns in build H6_r2). d keeps only
// bits 42 - 25 of "1 - m x r1", and those depend only on the bottom 43 bits of each part (1.0 = 2^61 adds nothing
// there). So station 8 now works out "0 - top share" already (its bottom 17 bits, in units of 2^26), beside the
// block; station 9 is one 43-bit subtract. The same numbers on every clock (test/reciprocal_equal_tb.v vs the old form).
reg [16:0] neg_top_8;                //-(the two top bits' share), its bottom 17 bits, in units of 2^26
reg signed [17:0] d_9;               //1 - m x r1, in units of 2^-36 (under 2^-19)
reg signed [45:0] rd_10;              //r1 x d, in units of 2^-62
reg [35:0] r2_11;                    //the answer, Q1.35

//The subtractions and adds, written out with their signs
localparam signed [44:0] ONE_Q42 = 45'sd1 <<< 42;     //1.0 with 42 bits after the point
wire signed [44:0] miss_5  = ONE_Q42 - $signed({2'b00, mr_4});                          //1 - m x r0
wire [42:0] miss_9 = {neg_top_8, 26'd0} - mr_8_low[42:0];                              //1 - m x r1 (bottom 43 bits)
wire signed [37:0] r1_sum  = $signed({11'd0, r0_6, 9'd0}) + (rd_6 >>> 17);              //r0 + r0 x d, Q1.26
wire signed [47:0] r2_sum  = $signed({12'd0, r1_10, 9'd0}) + (rd_10 >>> 27);           //r1 + r1 x d (one add:
                                                                                         //no rounding, it's exact
                                                                                         //enough, see the test)
//(2026-12-05) the 4 products on NAMED wires: their multiplier blocks then get these names (mr_4_now_0_s ...) instead of
//a number that changes whenever this file does (console.cst pins all 8 of them, 4 in each of the 2 reciprocals, by
//name: fix R moved the numbers). The same multiplies, the same blocks.
wire [42:0] mr_4_now = m_s[3][35:10] * r0_3;
wire signed [35:0] rd_6_now = $signed({1'b0, r0_5}) * d_5;
wire [60:0] mr_8_low_now = r1_low_7 * m_low_7;         //(26 x 35 bits: ONE DSP block; see mr_8's declaration)
wire signed [45:0] rd_10_now = $signed({1'b0, r1_9}) * d_9;
integer k;
always @(posedge clk) if (advance) begin
    //station 1: FIND the highest 1
    p_s[1] <= highest_one(area);
    area_1 <= area;
    //station 2: SHIFT it to the top
    p_s[2] <= p_s[1];
    m_s[2] <= area_1 << (6'd35 - p_s[1]);            //the highest 1 moves to bit 35: m between 1 and 2

    for (k = 3; k <= LATENCY; k = k + 1) begin
        p_s[k] <= p_s[k - 1];
        m_s[k] <= m_s[k - 1];
    end

    //station 4: m x r0
    r0_4 <= r0_3;
    mr_4 <= mr_4_now;
    //station 5: d = 1 - m x r0
    r0_5 <= r0_4;
    d_5 <= miss_5 >>> 16;
    //station 6: r0 x d
    r0_6 <= r0_5;
    rd_6 <= rd_6_now;
    //station 7: r1 = r0 + r0 x d
    r1_7 <= r1_sum[26:0];

    //station 8: m x r1
    r1_8 <= r1_7;
    mr_8_low <= mr_8_low_now;
    neg_top_8 <= 17'd0 - (r1_7[26] ? m_s[7][16:0] : 17'd0) - (m_s[7][35] ? {r1_7[7:0], 9'd0} : 17'd0);
    //station 9: d = 1 - m x r1
    r1_9 <= r1_8;
    d_9 <= miss_9[42:25];
    //station 10: r1 x d
    r1_10 <= r1_9;
    rd_10 <= rd_10_now;
    //station 11: r2 = r1 + r1 x d
    r2_11 <= r2_sum[35:0];
end

assign r = r2_11;
assign p = p_s[LATENCY];

endmodule
