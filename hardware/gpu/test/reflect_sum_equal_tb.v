`timescale 1ns/1ps
// reflect_sum_equal_tb.v (2026-12-05, fix L): reflect_uv.v's row sum, in one line (g0 + g1 + g2 + 8,192) against the
// tree ((g0 + g1) + (g2 + 8,192)), each in 34 bits as in the part: the same for edge values and 10,000,000 random ones.
module reflect_sum_equal_tb;
    function signed [33:0] old_sum(input signed [31:0] g0, input signed [31:0] g1, input signed [31:0] g2);
        old_sum = $signed({{2{g0[31]}}, g0}) + $signed({{2{g1[31]}}, g1}) + $signed({{2{g2[31]}}, g2}) + 34'sd8192;
    endfunction
    function signed [33:0] new_sum(input signed [31:0] g0, input signed [31:0] g1, input signed [31:0] g2);
        reg signed [33:0] pair, third;
        begin
            pair = $signed({{2{g0[31]}}, g0}) + $signed({{2{g1[31]}}, g1});
            third = $signed({{2{g2[31]}}, g2}) + 34'sd8192;
            new_sum = pair + third;
        end
    endfunction
    reg [31:0] e [0:5];
    integer i, j, k, different, tried;
    reg [31:0] a, b, c;
    initial begin
        e[0] = 32'h00000000; e[1] = 32'h7FFFFFFF; e[2] = 32'h80000000; e[3] = 32'hFFFFFFFF; e[4] = 32'h00001FFF; e[5] = 32'hFFFFE000;
        different = 0; tried = 0;
        for (i = 0; i < 6; i = i + 1) for (j = 0; j < 6; j = j + 1) for (k = 0; k < 6; k = k + 1) begin
            tried = tried + 1;
            if (old_sum(e[i], e[j], e[k]) !== new_sum(e[i], e[j], e[k])) different = different + 1;
        end
        for (i = 0; i < 10000000; i = i + 1) begin
            a = $urandom; b = $urandom; c = $urandom;
            tried = tried + 1;
            if (old_sum(a, b, c) !== new_sum(a, b, c)) different = different + 1;
        end
        $display("%0d of %0d different", different, tried);
        if (different == 0) $display("PASSED: every check is right"); else $display("FAILED");
        $finish;
    end
endmodule
