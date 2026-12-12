`timescale 1ns/1ps
// length_pick_equal_tb.v (2026-12-05, fix K): texture_coords.v's screen-step length, the old way (pick the bigger
// size, then ONE adder) against the new way (both sums made, the compare picks): the same 25 bits for every pair of
// slopes tried: every pair of edge values, and 10,000,000 random ones (at random sizes, both signs).
module length_pick_equal_tb;
    function [23:0] size_of(input signed [23:0] x);
        size_of = x[23] ? (~x + 24'd1) : x;
    endfunction
    function [24:0] old_length(input signed [23:0] u, input signed [23:0] v);
        reg [23:0] a, b;
        begin
            a = size_of(u); b = size_of(v);
            old_length = (a > b) ? ({1'b0, a} + {2'b00, b[23:1]}) : ({1'b0, b} + {2'b00, a[23:1]});
        end
    endfunction
    function [24:0] new_length(input signed [23:0] u, input signed [23:0] v);
        reg [23:0] a, b;
        reg [24:0] u_long, v_long;
        begin
            a = (u ^ {24{u[23]}}) + {23'd0, u[23]};         //(the size as the part now makes it: flip, then add the sign)
            b = (v ^ {24{v[23]}}) + {23'd0, v[23]};
            u_long = {1'b0, a} + {2'b00, b[23:1]};
            v_long = {1'b0, b} + {2'b00, a[23:1]};
            new_length = (a > b) ? u_long : v_long;
        end
    endfunction
    reg [23:0] edge_value [0:13];
    integer i, j, different, tried, shift;
    reg [23:0] u, v;
    initial begin
        edge_value[0] = 24'h000000; edge_value[1] = 24'h000001; edge_value[2] = 24'hFFFFFF; edge_value[3] = 24'h7FFFFF;
        edge_value[4] = 24'h800000; edge_value[5] = 24'h800001; edge_value[6] = 24'h7FFFFE; edge_value[7] = 24'h000002;
        edge_value[8] = 24'hFFFFFE; edge_value[9] = 24'h400000; edge_value[10] = 24'hC00000; edge_value[11] = 24'h5A5A5A;
        edge_value[12] = 24'h000003; edge_value[13] = 24'hFFFFFD;
        different = 0; tried = 0;
        for (i = 0; i < 14; i = i + 1) for (j = 0; j < 14; j = j + 1) begin
            tried = tried + 1;
            if (old_length(edge_value[i], edge_value[j]) !== new_length(edge_value[i], edge_value[j])) different = different + 1;
        end
        for (i = 0; i < 10000000; i = i + 1) begin
            shift = $urandom % 24;
            u = $signed($urandom) >>> (8 + shift);
            shift = $urandom % 24;
            v = $signed($urandom) >>> (8 + shift);
            if (($urandom % 16) == 0) v = u;
            if (($urandom % 16) == 0) v = -u;
            tried = tried + 1;
            if (old_length(u, v) !== new_length(u, v)) different = different + 1;
        end
        $display("%0d of %0d different", different, tried);
        if (different == 0) $display("PASSED: every check is right"); else $display("FAILED");
        $finish;
    end
endmodule
