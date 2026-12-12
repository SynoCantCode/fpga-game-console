// inv_sqrt17.v (2026-11-15, LAMPS MATH v3: inv_sqrt.v with 17 bits after the point instead of 30, and a 36-bit input:
// every multiply ~19 x 17 bits, ONE DSP block each; the 30-bit version used chains of blocks that were too slow on the
// chip. As accurate: the table sets the accuracy, 1 part in ~38,600. The math: light_model.py's inv_sqrt_v3.)
// (From inv_sqrt.v:)
// inv_sqrt.v
// THE INVERSE SQUARE ROOT UNIT (2026-11-14, the first piece of the LAMPS; simulation only so far): 1 / sqrt(v).
// A lamp's light on a corner depends on how much the corner FACES the lamp: (normal . to_lamp) / (to_lamp's length),
// and the length is sqrt(d2), d2 = to_lamp . to_lamp. Dividing by a square root = multiplying by 1 / sqrt(d2): this.
// The math is test/lighting/light_model.py's inv_sqrt(), number for number (test: test/inv_sqrt_tb.v).
//
//   v (a whole number, 1 .. 2^56 - 1)  ->  1 / sqrt(v) = y / 2^(30 + half)     (y in Q1.30: between 0.5 and 1)
//
// HOW (the same three steps as reciprocal.v):
//   1. SHRINK: v = m x 2^p, with p EVEN and m between 1 and 4.  Then 1 / sqrt(v) = (1 / sqrt(m)) / 2^(p / 2),
//      so only 1 / sqrt(m) has to be worked out, and "half" = p / 2 says how far to shift it back.
//      (p must be even: the square root of 2^p is then the whole power 2^(p / 2).)
//   2. TABLE:  a first guess y0 = 1 / sqrt(m) from m's top 8 bits (rsqrt_table.v, made by make_rsqrt_table.py):
//      off by at most ~1 part in 500.
//   3. NEWTON: one round of Newton's method for 1 / sqrt: y1 = y0 x (3 - m x y0^2) / 2. Each round squares the
//      error: ~1 / 500 -> ~1 / 300,000 (measured against the exact value: within 1 part in 44,000 everywhere).
//
// THE STATIONS (one job each; a number enters at station 1, its answer leaves station 6; all move on "advance"):
//   1  FIND     the position p of v's top 1 bit, rounded down to even
//   2  SHIFT    m = v moved so its top bit lands at bit 30 or 31 (Q2.30, 1.0 .. 4.0); half = p / 2
//   3  TABLE    y0 = the table's guess for m's top 8 bits (the table's own register is this station's)
//   4  SQUARE   y0^2                    (/ 2^30: Q1.30)
//   5  TIMES M  m x y0^2                (/ 2^30: about 1.0, Q2.30)
//   6  NEWTON   y0 x (3 - m x y0^2) / 2  (/ 2^31: Q1.30)
//
// TIMING NOTE: the three multiplies (30 x 30, 32 x 30, 30 x 32 bits) are each one station here. For the chip they
// may need splitting over 2 stations each, as the light unit's were (timing rule 4); measured when it's built in.
module inv_sqrt17 (
    input wire clk,
    input wire advance,                     //1 = every station moves one step this clock
    input wire [35:0] v,                    //the number (at least 1), entering station 1
    input wire valid_in,                    //rides along: 1 = this entry is a real number (for whoever uses it)
    output reg [17:0] y,                    //out of station 6: 1 / sqrt(v) = y / 2^(17 + half)
    output reg [5:0] half,
    output reg valid_out
);

//===== Station 1: FIND the top 1 bit (rounded down to an even position) =====
//(a "priority encoder": the highest bit that is 1 wins; v = 0 never comes in, but would give p = 0)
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
function [5:0] top_bit_even(input [35:0] n);
    reg [5:0] t;
    begin
        t = top_one({28'd0, n});
        top_bit_even = {t[5:1], 1'b0};          //rounded down to even
    end
endfunction

reg [35:0] s1_v;
reg [5:0] s1_p;
reg s1_valid;

always @(posedge clk) if (advance) begin
    s1_v <= v;
    s1_p <= top_bit_even(v);
    s1_valid <= valid_in;
end

//===== Station 2: SHIFT v so that m = v x 2^17 / 2^p (Q2.17: 1.0 .. 4.0) =====
//({v, 17 zeros} moved right by p, its bottom 19 bits: for p <= 17 that's v moved LEFT by 17 - p (nothing lost);
//for p > 17, v moved right by p - 17, the low bits dropped, as the model's (v << 17) >> p)
wire [52:0] s1_wide = {s1_v, 17'd0} >> s1_p;

reg [18:0] s2_m;
reg [5:0] s2_half;
reg s2_valid;

always @(posedge clk) if (advance) begin
    s2_m <= s1_wide[18:0];
    s2_half <= {1'b0, s1_p[5:1]};                          //p / 2
    s2_valid <= s1_valid;
end

//===== Station 3: TABLE: the first guess y0 = 1 / sqrt(m), from m's top 8 bits =====
wire [16:0] s3_y0;
rsqrt_table17 guess (.clk(clk), .enable(advance), .index(s2_m[18:11]), .value(s3_y0));

reg [18:0] s3_m;
reg [5:0] s3_half;
reg s3_valid;

always @(posedge clk) if (advance) begin
    s3_m <= s2_m;
    s3_half <= s2_half;
    s3_valid <= s2_valid;
end

//===== Station 4: SQUARE: y0^2 (Q1.17) =====
wire [33:0] s3_square = s3_y0 * s3_y0;

reg [16:0] s4_y0;
reg [16:0] s4_y0_squared;
reg [18:0] s4_m;
reg [5:0] s4_half;
reg s4_valid;

always @(posedge clk) if (advance) begin
    s4_y0 <= s3_y0;
    s4_y0_squared <= s3_square[33:17];
    s4_m <= s3_m;
    s4_half <= s3_half;
    s4_valid <= s3_valid;
end

//===== Station 5: TIMES M: m x y0^2 (Q2.17, about 1.0) =====
wire [35:0] s4_product = s4_m * s4_y0_squared;

reg [16:0] s5_y0;
reg [18:0] s5_t;
reg [5:0] s5_half;
reg s5_valid;

always @(posedge clk) if (advance) begin
    s5_y0 <= s4_y0;
    s5_t <= s4_product[35:17];
    s5_half <= s4_half;
    s5_valid <= s4_valid;
end

//===== Station 6: NEWTON: y1 = y0 x (3 - m x y0^2) / 2 (Q1.17) =====
//(t is always about 1.0, so 3 - t is about 2.0 and never below 0)
wire [19:0] s5_three_minus_t = 20'd393216 - {1'b0, s5_t};          //3.0 in Q2.17 = 3 x 2^17
wire [36:0] s5_newton = s5_y0 * s5_three_minus_t;

always @(posedge clk) if (advance) begin
    y <= s5_newton[35:18];
    half <= s5_half;
    valid_out <= s5_valid;
end

endmodule
