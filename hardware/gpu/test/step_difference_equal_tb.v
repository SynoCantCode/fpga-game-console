`timescale 1ns/1ps
// step_difference_equal_tb.v (2026-12-05, fix I): setup.v's step subtraction, the old way (ONE adder, "turned" goes
// into it) against the new way (both subtractions made, "turned" picks one): the same 17 bits for every input tried:
// every pair of edge values both ways, and 10,000,000 random ones.
module step_difference_equal_tb;
    function signed [16:0] old_difference(input signed [15:0] p, input signed [15:0] q, input turned);
        reg [16:0] t;
        begin
            t = {p[15], p} + ~{q[15], q} + {16'd0, !turned};
            old_difference = turned ? ~t : t;
        end
    endfunction
    function signed [16:0] new_difference(input signed [15:0] p, input signed [15:0] q, input turned);
        reg signed [16:0] ahead, back;
        begin
            ahead = {p[15], p} - {q[15], q};
            back = {q[15], q} - {p[15], p};
            new_difference = turned ? back : ahead;
        end
    endfunction
    reg [15:0] edge_value [0:11];
    integer i, j, k, different, tried;
    reg [15:0] p, q;
    reg turned;
    initial begin
        edge_value[0] = 16'h0000; edge_value[1] = 16'h0001; edge_value[2] = 16'hFFFF; edge_value[3] = 16'h7FFF;
        edge_value[4] = 16'h8000; edge_value[5] = 16'h8001; edge_value[6] = 16'h7FFE; edge_value[7] = 16'h0002;
        edge_value[8] = 16'hFFFE; edge_value[9] = 16'h4000; edge_value[10] = 16'hC000; edge_value[11] = 16'h5A5A;
        different = 0; tried = 0;
        for (i = 0; i < 12; i = i + 1) for (j = 0; j < 12; j = j + 1) for (k = 0; k < 2; k = k + 1) begin
            tried = tried + 1;
            if (old_difference(edge_value[i], edge_value[j], k[0]) !== new_difference(edge_value[i], edge_value[j], k[0]))
                different = different + 1;
        end
        for (i = 0; i < 10000000; i = i + 1) begin
            p = $urandom; q = $urandom; turned = $urandom;
            tried = tried + 1;
            if (old_difference(p, q, turned) !== new_difference(p, q, turned)) different = different + 1;
        end
        $display("%0d of %0d different", different, tried);
        if (different == 0) $display("PASSED: every check is right"); else $display("FAILED");
        $finish;
    end
endmodule
