// lamp_facing.v
// HOW MUCH A CORNER FACES A LAMP (2026-11-14, the second piece of the LAMPS; simulation only so far).
// The part of a lamp's light that both fade designs share (docs/GPU_lighting_fog_plan.md, "Lamps"): for one lamp at
// one corner,
//   to_lamp = lamp position - corner position         (camera space, Q16.16; held to +-2,048 units)
//   d2      = to_lamp . to_lamp                         (the distance squared, 2^32 = 1 unit squared; at least 1)
//   facing  = max(0, normal . to_lamp / sqrt(d2))       (0 .. 16,384 = 1.0, the same units as a sun's facing)
// The fade (how much dimmer with distance) is worked out from d2 by the next piece; d2 comes out for it.
// The math is test/lighting/light_model.py's lamp_facing_and_fade() (its facing and d2), number for number.
//
// THE STATIONS (one job each; a corner enters at station 1 and its facing leaves station 11; all move on "advance"):
//   1      TO LAMP   lamp - corner for x, y, z, each held to 28 bits (+-2,048 units)
//   2      PRODUCTS  the 3 squares (to_lamp x to_lamp) and the 3 normal x to_lamp
//   3      SUMS      d2 = the squares added (at least 1); nl = the normal products added
//   4 - 9  INV SQRT  1 / sqrt(d2) = y / 2^(30 + half): the inverse square root unit (inv_sqrt.v), while nl and d2
//                    ride along beside it (one named register per station: never a list, the RAM trap)
//   10     TIMES Y   nl x y
//   11     FACING    / 2^(30 + half), held to 0 .. 16,384 (a lamp behind the corner gives 0)
//
// TIMING NOTE: the multiplies (28 x 28, 16 x 28, 46 x 31 bits) are each one station here; for the chip they will be
// split and placed with the light unit's stations (timing rule 4), measured when the lamps are built in.
module lamp_facing (
    input wire clk,
    input wire advance,                     //1 = every station moves one step this clock
    input wire valid_in,                    //rides along (for the test and whoever uses it)

    //===== The corner entering station 1 =====
    input wire signed [15:0] normal_x,      //the turned normal (16,384 = 1.0), from the light unit's station 4
    input wire signed [15:0] normal_y,
    input wire signed [15:0] normal_z,
    input wire signed [31:0] corner_x,      //the corner's camera-space position (Q16.16), from projection
    input wire signed [31:0] corner_y,
    input wire signed [31:0] corner_z,

    //===== The setting =====
    input wire signed [31:0] lamp_x,        //the lamp's camera-space position (Q16.16)
    input wire signed [31:0] lamp_y,
    input wire signed [31:0] lamp_z,

    //===== Out of station 11 =====
    output reg [14:0] facing,               //0 .. 16,384
    output reg [55:0] d2,                   //the distance squared (for the fade)
    output reg valid_out
);

localparam signed [32:0] REACH_TOP = 33'sd134217727;      //2^27 - 1: to_lamp is held to 28 bits signed
localparam signed [32:0] REACH_BOTTOM = -33'sd134217728;  //-2^27

//hold a difference (33 bits) to 28 bits signed
function signed [27:0] hold28(input signed [32:0] v);
    hold28 = (v > REACH_TOP) ? REACH_TOP[27:0] : (v < REACH_BOTTOM) ? REACH_BOTTOM[27:0] : v[27:0];
endfunction

//===== Station 1: TO LAMP =====
reg signed [27:0] s1_tx, s1_ty, s1_tz;
reg signed [15:0] s1_nx, s1_ny, s1_nz;
reg s1_valid;

always @(posedge clk) if (advance) begin
    s1_tx <= hold28($signed({lamp_x[31], lamp_x}) - $signed({corner_x[31], corner_x}));
    s1_ty <= hold28($signed({lamp_y[31], lamp_y}) - $signed({corner_y[31], corner_y}));
    s1_tz <= hold28($signed({lamp_z[31], lamp_z}) - $signed({corner_z[31], corner_z}));
    s1_nx <= normal_x;
    s1_ny <= normal_y;
    s1_nz <= normal_z;
    s1_valid <= valid_in;
end

//===== Station 2: PRODUCTS =====
reg [54:0] s2_sq_x, s2_sq_y, s2_sq_z;              //each square is at most 2^54 (never below 0)
reg signed [43:0] s2_nt_x, s2_nt_y, s2_nt_z;       //normal x to_lamp: 16 x 28 bits signed
reg s2_valid;

always @(posedge clk) if (advance) begin
    s2_sq_x <= s1_tx * s1_tx;
    s2_sq_y <= s1_ty * s1_ty;
    s2_sq_z <= s1_tz * s1_tz;
    s2_nt_x <= s1_nx * s1_tx;
    s2_nt_y <= s1_ny * s1_ty;
    s2_nt_z <= s1_nz * s1_tz;
    s2_valid <= s1_valid;
end

//===== Station 3: SUMS =====
wire [55:0] s2_sum = s2_sq_x + s2_sq_y + s2_sq_z;   //at most 3 x 2^54: fits 56 bits

reg [55:0] s3_d2;
reg signed [45:0] s3_nl;
reg s3_valid;

always @(posedge clk) if (advance) begin
    s3_d2 <= (s2_sum == 0) ? 56'd1 : s2_sum;         //at least 1 (a lamp exactly at the corner)
    s3_nl <= s2_nt_x + s2_nt_y + s2_nt_z;
    s3_valid <= s2_valid;
end

//===== Stations 4 - 9: INV SQRT, with nl and d2 riding along =====
wire [30:0] s9_y;
wire [5:0] s9_half;
wire s9_valid;
inv_sqrt root (.clk(clk), .advance(advance), .v(s3_d2), .valid_in(s3_valid), .y(s9_y), .half(s9_half),
               .valid_out(s9_valid));

reg signed [45:0] s4_nl, s5_nl, s6_nl, s7_nl, s8_nl, s9_nl;
reg [55:0] s4_d2, s5_d2, s6_d2, s7_d2, s8_d2, s9_d2;

always @(posedge clk) if (advance) begin
    s4_nl <= s3_nl;  s5_nl <= s4_nl;  s6_nl <= s5_nl;  s7_nl <= s6_nl;  s8_nl <= s7_nl;  s9_nl <= s8_nl;
    s4_d2 <= s3_d2;  s5_d2 <= s4_d2;  s6_d2 <= s5_d2;  s7_d2 <= s6_d2;  s8_d2 <= s7_d2;  s9_d2 <= s8_d2;
end

//===== Station 10: TIMES Y =====
reg signed [77:0] s10_product;                    //46 bits signed x 31 bits (as a positive number)
reg [5:0] s10_half;
reg [55:0] s10_d2;
reg s10_valid;

always @(posedge clk) if (advance) begin
    s10_product <= s9_nl * $signed({1'b0, s9_y});
    s10_half <= s9_half;
    s10_d2 <= s9_d2;
    s10_valid <= s9_valid;
end

//===== Station 11: FACING =====
//(the shift keeps the sign, as the model's >> on a negative number: rounds toward minus infinity)
wire signed [77:0] s10_shifted = s10_product >>> (7'd30 + {1'b0, s10_half});

always @(posedge clk) if (advance) begin
    facing <= (s10_shifted < 0) ? 15'd0 : (s10_shifted > 78'sd16384) ? 15'd16384 : s10_shifted[14:0];
    d2 <= s10_d2;
    valid_out <= s10_valid;
end

endmodule
