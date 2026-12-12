`timescale 1ns/1ps
// redundant_signs_equal_tb.v (2026-12-05, fix U): raster.v's "how many bits below the sign repeat it", the counting loop
// against the tree (the part's own text): every run length 0 .. 31 for both signs with 20,000 random tails each, and
// 3,000,000 random numbers.
module redundant_signs_equal_tb;
function [5:0] top_one(input [63:0] v);
    reg [15:0] any4;                     //4 bits number i have a 1
    reg [31:0] place4;                   //where in them (2 bits each)
    reg [3:0] any16;                     //16 bits number g have a 1
    reg [15:0] place16;                  //where in them (4 bits each)
    reg [1:0] four, sixteen;
    integer i, g;
    begin
        for (i = 0; i < 16; i = i + 1) begin
            any4[i] = |v[4 * i +: 4];
            place4[2 * i +: 2] = v[4 * i + 3] ? 2'd3 : v[4 * i + 2] ? 2'd2 : v[4 * i + 1] ? 2'd1 : 2'd0;
        end
        for (g = 0; g < 4; g = g + 1) begin
            any16[g] = |any4[4 * g +: 4];
            four = any4[4 * g + 3] ? 2'd3 : any4[4 * g + 2] ? 2'd2 : any4[4 * g + 1] ? 2'd1 : 2'd0;
            place16[4 * g +: 4] = {four, place4[2 * (4 * g + four) +: 2]};
        end
        sixteen = any16[3] ? 2'd3 : any16[2] ? 2'd2 : any16[1] ? 2'd1 : 2'd0;
        top_one = {sixteen, place16[4 * sixteen +: 4]};
    end
endfunction
function [4:0] new_signs(input [31:0] v);      //how many of bits 30, 29 ... equal bit 31, from the top
    reg [30:0] differs;
    reg [5:0] place;
    begin
        differs = v[30:0] ^ {31{v[31]}};
        place = top_one({32'd0, differs, 1'b1});
        new_signs = ~place[4:0];
    end
endfunction
function [4:0] old_signs(input [31:0] v);
    integer b;
    reg going;
    begin
        old_signs = 5'd0;
        going = 1'b1;
        for (b = 30; b >= 0; b = b - 1)
            if (going && v[b] == v[31]) old_signs = old_signs + 5'd1;
            else going = 1'b0;
    end
endfunction
    reg [31:0] v, tail;
    integer run, s, k, i, different, tried;
    task one; begin tried = tried + 1; if (old_signs(v) !== new_signs(v)) different = different + 1; end endtask
    initial begin
        different = 0; tried = 0;
        for (s = 0; s < 2; s = s + 1) for (run = 0; run <= 31; run = run + 1) for (k = 0; k < 20000; k = k + 1) begin
            // the sign, then "run" bits equal to it, then (if any are left) one different bit and a random tail
            tail = $urandom;
            v = {32{s[0]}};
            if (run < 31) begin
                v[30 - run] = !s[0];
                for (i = 29 - run; i >= 0; i = i - 1) v[i] = tail[i];
            end
            one;
        end
        for (k = 0; k < 3000000; k = k + 1) begin v = $urandom; one; end
        $display("%0d of %0d different", different, tried);
        if (different == 0) $display("PASSED: every check is right"); else $display("FAILED");
        $finish;
    end
endmodule
