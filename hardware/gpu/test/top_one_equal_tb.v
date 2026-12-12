`timescale 1ns/1ps
// top_one_equal_tb.v (2026-12-05, fix R): every part's "highest 1 bit" loop, as it was, against the tree that replaced
// it (the same wrapper text as in the part). For each: 0, every single bit, every bit with random bits below it, and
// 2,000,000 random numbers of random lengths. Made by scratchpad fixR.py from the parts' own text.
module top_one_equal_tb;
//(2026-12-05, fix R) WHERE THE HIGHEST 1 BIT IS (0 for 0), as a TREE: each 4 bits, then each 16, then all 64.
//The loop "for every bit: if it is 1, the answer is its number" gives the same answer, but Gowin builds it as a chain:
//11 - 12 steps in a row in the synthesized design (tools/logic_depth.py) where the tree is about 5, with fewer cells.
//The same function sits in every part that needs it; test/top_one_equal_tb.v compares each part's old loop with it.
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

function [4:0] old_fog(input [31:0] v);
    integer b;
    begin
        old_fog = 5'd0;
        for (b = 1; b < 32; b = b + 1)
            if (v[b]) old_fog = b[4:0];
    end
endfunction

function [4:0] new_fog(input [31:0] v);
    reg [5:0] t;
    begin
        t = top_one({32'd0, v});
        new_fog = t[4:0];
    end
endfunction

function [5:0] old_inv_sqrt17(input [35:0] n);
    integer i;
    begin
        old_inv_sqrt17 = 0;
        for (i = 0; i < 36; i = i + 1)
            if (n[i]) old_inv_sqrt17 = i[5:0];
        old_inv_sqrt17 = {old_inv_sqrt17[5:1], 1'b0};          //rounded down to even
    end
endfunction

function [5:0] new_inv_sqrt17(input [35:0] n);
    reg [5:0] t;
    begin
        t = top_one({28'd0, n});
        new_inv_sqrt17 = {t[5:1], 1'b0};          //rounded down to even
    end
endfunction

function [5:0] old_lamp_fade(input [55:0] v);
    integer b;
    begin
        old_lamp_fade = 6'd0;
        for (b = 1; b < 56; b = b + 1)
            if (v[b]) old_lamp_fade = b[5:0];
    end
endfunction

function [5:0] new_lamp_fade(input [55:0] v);
    new_lamp_fade = top_one({8'd0, v});
endfunction

function [4:0] old_lamp_light3(input [26:0] v);
    integer b;
    begin
        old_lamp_light3 = 5'd0;
        for (b = 0; b < 27; b = b + 1)
            if (v[b]) old_lamp_light3 = b[4:0] + 5'd1;
    end
endfunction

function [4:0] new_lamp_light3(input [26:0] v);              //(the highest 1's place + 1 = the place in v moved up one bit)
    reg [5:0] t;
    begin
        t = top_one({36'd0, v, 1'b0});
        new_lamp_light3 = t[4:0];
    end
endfunction

function [5:0] old_reciprocal(input [35:0] v);
    integer i;
    begin
        old_reciprocal = 0;
        for (i = 0; i < 36; i = i + 1)
            if (v[i]) old_reciprocal = i;
    end
endfunction

function [5:0] new_reciprocal(input [35:0] v);
    new_reciprocal = top_one({28'd0, v});
endfunction

function [5:0] old_setup(input [53:0] v);
    integer b;
    begin
        old_setup = 6'd0;
        for (b = 0; b < 54; b = b + 1)
            if (v[b]) old_setup = b + 1;
    end
endfunction

function [5:0] new_setup(input [53:0] v);             //(the highest 1's place + 1 = the place in v moved up one bit)
    new_setup = top_one({9'd0, v, 1'b0});
endfunction

function [4:0] old_texture_coords(input [25:0] x);
    integer i;
    begin
        old_texture_coords = 5'd0;
        for (i = 1; i < 26; i = i + 1)
            if (x[i]) old_texture_coords = i;
    end
endfunction

function [4:0] new_texture_coords(input [25:0] x);
    reg [5:0] t;
    begin
        t = top_one({38'd0, x});
        new_texture_coords = t[4:0];
    end
endfunction

function [5:0] old_raster(input [31:0] number);
    integer b;
    begin
        old_raster = 6'd0;
        for (b = 0; b < 32; b = b + 1)
            if (number[b]) old_raster = b;
    end
endfunction

function [5:0] new_raster(input [31:0] number);
    new_raster = top_one({32'd0, number});
endfunction

    reg [63:0] v, below;
    integer i, k, different, tried;
    task one; begin
        tried = tried + 1;
        if (old_fog(v[31:0]) !== new_fog(v[31:0])) different = different + 1;
        if (old_inv_sqrt17(v[35:0]) !== new_inv_sqrt17(v[35:0])) different = different + 1;
        if (old_lamp_fade(v[55:0]) !== new_lamp_fade(v[55:0])) different = different + 1;
        if (old_lamp_light3(v[26:0]) !== new_lamp_light3(v[26:0])) different = different + 1;
        if (old_reciprocal(v[35:0]) !== new_reciprocal(v[35:0])) different = different + 1;
        if (old_setup(v[53:0]) !== new_setup(v[53:0])) different = different + 1;
        if (old_texture_coords(v[25:0]) !== new_texture_coords(v[25:0])) different = different + 1;
        if (old_raster(v[31:0]) !== new_raster(v[31:0])) different = different + 1;
    end endtask
    initial begin
        different = 0; tried = 0;
        v = 0; one;
        for (i = 0; i < 64; i = i + 1) begin
            v = 64'd1 << i; one;
            for (k = 0; k < 2000; k = k + 1) begin
                below = {$urandom, $urandom};
                v = (64'd1 << i) | (below & ((64'd1 << i) - 64'd1));
                one;
            end
        end
        for (i = 0; i < 2000000; i = i + 1) begin
            v = {$urandom, $urandom} >> ($urandom % 64);
            one;
        end
        $display("%0d of %0d numbers gave a different answer in some part (8 parts each)", different, tried);
        if (different == 0) $display("PASSED: every check is right"); else $display("FAILED");
        $finish;
    end
endmodule
