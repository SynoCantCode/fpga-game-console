`timescale 1ns/1ps
// pixel_sides_equal_tb.v (2026-12-05, fix N): texture_coords.v's 4 pixels, the old way (centre + (-dx) + (-dy) in one
// line) against the new way (the left / right side first, then - dy or + dy): the same 22 bits for all 4 pixels, for
// edge values and 5,000,000 random centres and slopes (at random sizes, so the clamp is reached too).
module pixel_sides_equal_tb;
    function signed [21:0] clamp22(input signed [48:0] x);
        clamp22 = (x[48:21] == {28{x[48]}}) ? x[21:0] : {x[48], {21{!x[48]}}};
    endfunction
    function signed [21:0] pixel_of(input signed [21:0] centre_, input signed [23:0] dx, input signed [23:0] dy,
                                    input right, input down_);
        reg signed [28:0] sum;
        begin
            sum = $signed({centre_, 5'd0}) + (right ? dx : -dx) + (down_ ? dy : -dy);
            pixel_of = clamp22(sum >>> 5);
        end
    endfunction
    function signed [21:0] pixel_from_side(input signed [28:0] side, input signed [23:0] dy, input down_);
        reg signed [28:0] sum;
        begin
            sum = down_ ? (side + dy) : (side - dy);
            pixel_from_side = clamp22(sum >>> 5);
        end
    endfunction
    reg signed [21:0] c;
    reg signed [23:0] dx, dy;
    reg signed [28:0] left, right;
    integer i, k, different, tried, clamped;
    reg [21:0] ec [0:5];
    reg [23:0] ed [0:6];
    task one;
        begin
            left = $signed({c, 5'd0}) - dx;
            right = $signed({c, 5'd0}) + dx;
            tried = tried + 1;
            if (pixel_of(c, dx, dy, 1'b0, 1'b0) !== pixel_from_side(left, dy, 1'b0)
             || pixel_of(c, dx, dy, 1'b1, 1'b0) !== pixel_from_side(right, dy, 1'b0)
             || pixel_of(c, dx, dy, 1'b0, 1'b1) !== pixel_from_side(left, dy, 1'b1)
             || pixel_of(c, dx, dy, 1'b1, 1'b1) !== pixel_from_side(right, dy, 1'b1)) different = different + 1;
            if (pixel_of(c, dx, dy, 1'b1, 1'b1) === 22'h1FFFFF || pixel_of(c, dx, dy, 1'b0, 1'b0) === 22'h200000) clamped = clamped + 1;
        end
    endtask
    integer a, b, d;
    initial begin
        ec[0] = 22'h000000; ec[1] = 22'h1FFFFF; ec[2] = 22'h200000; ec[3] = 22'h3FFFFF; ec[4] = 22'h000001; ec[5] = 22'h1FFFFE;
        ed[0] = 24'h000000; ed[1] = 24'h7FFFFF; ed[2] = 24'h800000; ed[3] = 24'hFFFFFF; ed[4] = 24'h000001; ed[5] = 24'h00001F; ed[6] = 24'hFFFFE0;
        different = 0; tried = 0; clamped = 0;
        for (a = 0; a < 6; a = a + 1) for (b = 0; b < 7; b = b + 1) for (d = 0; d < 7; d = d + 1) begin
            c = ec[a]; dx = ed[b]; dy = ed[d]; one;
        end
        for (i = 0; i < 5000000; i = i + 1) begin
            c = $urandom;
            k = $urandom % 20;  dx = $signed($urandom) >>> (8 + k);
            k = $urandom % 20;  dy = $signed($urandom) >>> (8 + k);
            one;
        end
        $display("%0d of %0d different (the clamp reached on %0d)", different, tried, clamped);
        if (different == 0 && clamped > 1000) $display("PASSED: every check is right"); else $display("FAILED");
        $finish;
    end
endmodule
