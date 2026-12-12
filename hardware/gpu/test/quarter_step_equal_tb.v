`timescale 1ns/1ps
// quarter_step_equal_tb.v (2026-12-05, fix T): texture_coords.v's quarters() (x 3 by an adder, then a pick with two
// negates) against quarter_step (one adder: x + 2x, x + 0, x - 2x, x - 4x): the same 27 bits for EVERY slope (all
// 16,777,216 of them) in all 4 cases.
module quarter_step_equal_tb;
    function signed [26:0] quarters(input signed [23:0] slope, input far_side, input second_sample);
        reg signed [26:0] once, three;
        begin
            once = slope;
            three = once + (once <<< 1);
            case ({far_side, second_sample})
                2'b00: quarters = three;
                2'b01: quarters = once;
                2'b10: quarters = -once;
                default: quarters = -three;
            endcase
        end
    endfunction
    reg signed [23:0] slope;
    wire signed [26:0] s00, s01, s10, s11;
    quarter_step a (.slope(slope), .far_side(1'b0), .second_sample(1'b0), .step(s00));
    quarter_step b (.slope(slope), .far_side(1'b0), .second_sample(1'b1), .step(s01));
    quarter_step c (.slope(slope), .far_side(1'b1), .second_sample(1'b0), .step(s10));
    quarter_step d (.slope(slope), .far_side(1'b1), .second_sample(1'b1), .step(s11));
    integer i, different;
    initial begin
        different = 0;
        for (i = 0; i < 16777216; i = i + 1) begin
            slope = i; #1;
            if (s00 !== quarters(slope, 1'b0, 1'b0) || s01 !== quarters(slope, 1'b0, 1'b1)
             || s10 !== quarters(slope, 1'b1, 1'b0) || s11 !== quarters(slope, 1'b1, 1'b1)) different = different + 1;
        end
        $display("%0d of 16777216 slopes different (4 cases each)", different);
        if (different == 0) $display("PASSED: every check is right"); else $display("FAILED");
        $finish;
    end
endmodule
