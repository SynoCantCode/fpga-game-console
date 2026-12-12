// lamp_fade.v
// A LAMP'S FADE WITH DISTANCE, FROM A TABLE (2026-11-14, the third piece of the LAMPS; simulation only so far).
// The user's pick (2026-11-14, 9 AM): the fade comes from a table per lamp that the program fills, not a formula on
// the chip (fewer DSP blocks; any curve: the program can still write 1 / (1 + k x d^2) into it).
// The math is test/lighting/light_model.py's lamp_row() + lamp_fade(), number for number (test: test/lamp_fade_tb.v).
//
// HOW FAR: d2, the distance squared (2^32 = 1 unit squared, from lamp_facing.v). The table's 256 rows are spaced by
// DOUBLINGS of d2 (16 rows a doubling, 16 doublings), the same layout as fog's table:
//   p = where d2's top 1 bit is;  e = p - (24 + r) = which doubling (0 .. 15);  the 4 bits under the top bit = the row
//   within the doubling;  the next 8 bits = the FRACTION of the way to the next row.
//   Closer than the table (e < 0): row 0 (full strength up close); farther (e > 15): the last row.
// The lamp's RANGE r (-8 .. 7) slides the table: it covers d2 from 2^(r - 8) to 2^(r + 8) units squared
// (r = 0: 1/16 .. 16 units away; r = 4: 1/4 .. 64; r = -4: 1/64 .. 4).
// A row holds this row's fade (bits 0 - 7) and the next row's (bits 8 - 15); the two are blended by the fraction:
//   fade (0 .. 256, 256 = 1.0) = (this x (256 - fraction) + next x fraction) / 256, where 255 counts as 256.
//
// THE STATIONS (a corner's d2 enters at station 1, its fade leaves station 5; all move on "advance"):
//   1  FIND    where d2's top 1 bit is
//   2  ROW     d2 shifted so that bit is on top: the row and the fraction
//   3  TABLE   the row's two values (the table: 256 x 16 bits, written through the write port; starts all 0 = dark)
//   4  PARTS   this x (256 - fraction), next x fraction (two small multiplies, from logic)
//   5  FADE    their sum / 256; 255 counts as 1.0
// (The same split as fog's: its PARTS and AMOUNT in one clock missed by 0.94 ns in a layout-2 build.)
// The table is written only while no lit triangle is being drawn (the program sets lamps between objects, as fog's
// table and the SUN LIGHTS), so a write and a read never meet on one row in one clock.
module lamp_fade (
    input wire clk,
    input wire advance,                     //1 = every station moves one step this clock
    input wire valid_in,                    //rides along (for the test and whoever uses it)
    input wire [55:0] d2,                   //the distance squared, entering station 1

    //===== Settings =====
    input wire signed [3:0] range,          //the lamp's range r (-8 .. 7)
    input wire table_write,                 //1 for one clock: row table_row of lamp table_which's table = table_word
    input wire table_which,                 //  (2026-11-17: both lamps' tables are in this one memory)
    input wire read_which,                  //which lamp's table the d2 now in station 2 reads
    input wire [7:0] table_row,
    input wire [15:0] table_word,           //this row's fade (bits 0 - 7), the next row's (bits 8 - 15)

    //===== Out of station 5 =====
    output reg [8:0] fade,                  //0 .. 256
    output reg valid_out
);

//where the top 1 bit of a 56-bit number is (0 for the number 0; d2 is always at least 1)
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
function [5:0] top_bit(input [55:0] v);
    top_bit = top_one({8'd0, v});
endfunction

//===== Station 1: FIND =====
reg [55:0] s1_d2;
reg [5:0] s1_p;
reg s1_valid;

always @(posedge clk) if (advance) begin
    s1_d2 <= d2;
    s1_p <= top_bit(d2);
    s1_valid <= valid_in;
end

//===== Station 2: ROW =====
//e = p - (24 + r), as a signed number (p 0 .. 55, r -8 .. 7: e from -31 to 47)
wire signed [7:0] s1_e = $signed({2'b00, s1_p}) - 8'sd24 - {{4{range[3]}}, range};
wire [55:0] s1_shifted = s1_d2 << (6'd55 - s1_p);       //the top 1 bit at position 55

reg [7:0] s2_row, s2_fraction;
reg s2_valid;

always @(posedge clk) if (advance) begin
    if (s1_e < 0) begin                                 //closer than the table: full strength
        s2_row <= 8'd0;
        s2_fraction <= 8'd0;
    end else if (s1_e > 15) begin                       //farther than the table: the last row
        s2_row <= 8'd255;
        s2_fraction <= 8'd0;
    end else begin
        s2_row <= {s1_e[3:0], s1_shifted[54:51]};
        s2_fraction <= s1_shifted[50:43];
    end
    s2_valid <= s1_valid;
end

//===== Station 3: TABLE (the one memory here: 256 rows of 16 bits) =====
reg [15:0] rows [0:511];                //lamp 0's 256 rows, then lamp 1's
reg [15:0] s3_word;
reg [7:0] s3_fraction;
reg s3_valid;

integer init_i;
initial for (init_i = 0; init_i < 512; init_i = init_i + 1) rows[init_i] = 16'd0;    //dark until it's filled

always @(posedge clk) begin
    if (table_write) rows[{table_which, table_row}] <= table_word;
    if (advance) begin
        s3_word <= rows[{read_which, s2_row}];
        s3_fraction <= s2_fraction;
        s3_valid <= s2_valid;
    end
end

//===== Station 4: PARTS =====
wire [8:0] s3_rest = 9'd256 - {1'b0, s3_fraction};
wire [16:0] s3_this_part /* synthesis syn_dspstyle = "logic" */;
wire [15:0] s3_next_part /* synthesis syn_dspstyle = "logic" */;
assign s3_this_part = s3_word[7:0] * s3_rest;
assign s3_next_part = s3_word[15:8] * s3_fraction;

reg [16:0] s4_this_part;
reg [15:0] s4_next_part;
reg s4_valid;

always @(posedge clk) if (advance) begin
    s4_this_part <= s3_this_part;
    s4_next_part <= s3_next_part;
    s4_valid <= s3_valid;
end

//===== Station 5: FADE =====
wire [16:0] s4_sum = s4_this_part + {1'b0, s4_next_part};
wire [7:0] s4_f8 = s4_sum[15:8];

always @(posedge clk) if (advance) begin
    fade <= {1'b0, s4_f8} + {8'd0, s4_f8[7]};           //255 -> 256 (as fog's)
    valid_out <= s4_valid;
end

endmodule
