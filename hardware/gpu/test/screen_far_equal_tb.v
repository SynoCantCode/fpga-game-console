`timescale 1ns/1ps
// screen_far_equal_tb.v (2026-12-05, fix Q): projection.v's "too far off the screen", the old way (the middle + or -
// d, then compared with +-32,000) against the new way (d compared with limits that have the middle in them): the
// same answer for x and y, for every d within 70,000 of 0, within 70,000 of both ends of 48 bits (where the old sum
// wraps around), and 10,000,000 random d's of random sizes.
module screen_far_equal_tb;
    function old_far(input signed [47:0] d, input is_x);
        reg signed [47:0] sxy;
        begin
            sxy = is_x ? (48'sd10240 + d) : (48'sd5760 - d);
            old_far = (sxy > 48'sd32000) || (sxy < -48'sd32000);
        end
    endfunction
    function new_far(input signed [47:0] d, input is_x);
        new_far = is_x ? ((d > 48'sd21760) || (d < -48'sd42240)) : ((d < -48'sd26240) || (d > 48'sd37760));
    endfunction
    integer i, k, different, tried, far_count;
    reg signed [47:0] d;
    task one; begin
        tried = tried + 2;
        if (old_far(d, 1'b1) !== new_far(d, 1'b1)) different = different + 1;
        if (old_far(d, 1'b0) !== new_far(d, 1'b0)) different = different + 1;
        if (old_far(d, 1'b1)) far_count = far_count + 1;
    end endtask
    initial begin
        different = 0; tried = 0; far_count = 0;
        for (i = -70000; i <= 70000; i = i + 1) begin
            d = i; one;
            d = 48'sh7FFFFFFFFFFF - (i + 70000); one;         // up to the top end
            d = 48'sh800000000000 + (i + 70000); one;         // from the bottom end
        end
        for (i = 0; i < 10000000; i = i + 1) begin
            k = $urandom % 40;
            d = $signed({$urandom, $urandom}) >>> (16 + k);
            one;
        end
        $display("%0d of %0d different (too far: %0d)", different, tried, far_count);
        if (different == 0 && far_count > 100000) $display("PASSED: every check is right"); else $display("FAILED");
        $finish;
    end
endmodule
