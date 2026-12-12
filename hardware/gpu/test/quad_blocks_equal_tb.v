// old blocks_of (one value after another) vs new (all pairs at once): {more, other, one} must match exactly
module blocks_tb;
function [16:0] blocks_old(input [39:0] first, input [39:0] second);
    reg [7:0] b [0:7]; reg [7:0] one, other; reg found, more; integer k;
    begin
        for (k = 0; k < 4; k = k + 1) begin b[2*k] = first[10*k+2 +: 8]; b[2*k+1] = second[10*k+2 +: 8]; end
        one = b[0]; other = b[0]; found = 1'b0; more = 1'b0;
        for (k = 1; k < 8; k = k + 1)
            if (b[k] != one) begin
                if (!found) begin other = b[k]; found = 1'b1; end
                else if (b[k] != other) more = 1'b1;
            end
        blocks_old = {more, other, one};
    end
endfunction
`include "quad_blocks_new.vh"
reg [39:0] f, s; integer i, k, bad; reg [7:0] pool [0:3];
initial begin
    bad = 0;
    for (i = 0; i < 3000000; i = i + 1) begin
        f = {$random, $random}; s = {$random, $random};
        if (i % 2) begin
            for (k = 0; k < 4; k = k + 1) pool[k] = $random;
            for (k = 0; k < 4; k = k + 1) begin
                f[10*k+2 +: 8] = pool[{$random} % (1 + i % 4)];
                s[10*k+2 +: 8] = pool[{$random} % (1 + i % 4)];
            end
        end
        #1; if (blocks_old(f, s) !== blocks_of(f, s)) bad = bad + 1;
    end
    $display("%0d of 3000000 different", bad); $finish;
end
endmodule
