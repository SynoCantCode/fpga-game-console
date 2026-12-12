`timescale 1ns/1ps
// second_texel_equal_tb.v (2026-12-05, fix O): texel_axis.v's second texel, the old way (the first texel + 1) against
// the new way (the whole part of place + 128): the same 15 bits for EVERY place (all 4,194,304 of them), both with
// bilinear on and off.
module second_texel_equal_tb;
    reg signed [21:0] place;
    reg bilinear;
    reg signed [22:0] back, ahead;
    reg signed [14:0] first, old_second, new_second;
    integer i, b, different;
    initial begin
        different = 0;
        for (b = 0; b < 2; b = b + 1) begin
            bilinear = b;
            for (i = 0; i < 4194304; i = i + 1) begin
                place = i;
                back = $signed({place[21], place}) - 23'sd128;
                first = bilinear ? back[22:8] : {place[21], place[21:8]};
                old_second = bilinear ? (first + 15'sd1) : first;
                ahead = $signed({place[21], place}) + 23'sd128;
                new_second = bilinear ? ahead[22:8] : first;
                if (old_second !== new_second) different = different + 1;
            end
        end
        $display("%0d of 8388608 different", different);
        if (different == 0) $display("PASSED: every check is right"); else $display("FAILED");
        $finish;
    end
endmodule
