`timescale 1ns/1ps
// abs_flip_equal_tb.v (2026-12-05, fix V): a 40-bit size, "(x < 0) ? -x : x" against "(x ^ sign) + the sign bit": the
// same 40 bits for edge values (the most negative number too), every power of two both ways, and 10,000,000 random
// numbers of random sizes.
module abs_flip_equal_tb;
    function [39:0] old_abs(input signed [39:0] x); old_abs = (x < 40'sd0) ? -x : x; endfunction
    function [39:0] new_abs(input signed [39:0] x);
        reg [39:0] flip;
        begin
            flip = x ^ {40{x[39]}};
            new_abs = flip + {39'd0, x[39]};
        end
    endfunction
    reg signed [39:0] x;
    integer i, k, different, tried;
    task one; begin tried = tried + 1; if (old_abs(x) !== new_abs(x)) different = different + 1; end endtask
    initial begin
        different = 0; tried = 0;
        x = 0; one;  x = 40'sh8000000000; one;  x = 40'sh7FFFFFFFFF; one;  x = -40'sd1; one;  x = 40'sd1; one;
        for (i = 0; i < 40; i = i + 1) begin
            x = 40'd1 << i; one;  x = -(40'sd1 <<< i); one;  x = (40'd1 << i) - 40'd1; one;  x = -(40'sd1 <<< i) + 40'sd1; one;
        end
        for (i = 0; i < 10000000; i = i + 1) begin
            k = $urandom % 40;
            x = $signed({$urandom, $urandom}) >>> (24 + k);
            one;
        end
        $display("%0d of %0d different", different, tried);
        if (different == 0) $display("PASSED: every check is right"); else $display("FAILED");
        $finish;
    end
endmodule
