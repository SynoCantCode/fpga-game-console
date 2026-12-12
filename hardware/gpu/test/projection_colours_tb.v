// projection_colours_tb.v
// Test for projection's corner colours (smooth shading part 1, 2026-11-12): every triangle carries 3 colours, one per
// corner, and each must come out with ITS OWN three, in order (corner 0 at bits 0 - 31, 1 at 32 - 63, 2 at 64 - 95).
// Triangles are fed back to back (with a pause after 1 in 3: 2026-11-13), setup takes them at random moments (so the line stops and starts), and every 5th
// triangle has a corner behind the camera, so projection drops it: the colours of the triangles around a dropped one
// must not shift. Checks: the right number come out, each with exactly its own colours, and the drop count.
// TEXTURES (2026-11-15): every triangle also carries "textured", a slot and 6 u, v numbers (random), which wait in a
// queue beside the line: each kept triangle must come out with exactly its own, around the dropped ones too.
`timescale 1ns / 1ps

module projection_colours_tb;

    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;

    reg matrix_valid = 0;
    wire matrix_ready;
    reg [415:0] matrix = 0;           //(the normal scale on top: 0, no lighting here)
    reg tri_valid = 0;
    wire tri_ready;
    reg [287:0] corners = 0;
    reg [95:0] colour_in = 0;
    reg [3:0] switches_in = 4'b1111;
    reg textured_in = 0;  reg [7:0] texture_slot_in = 0;  reg [191:0] uvs_in = 0;
    reg [1:0] blend_in = 0;  wire [1:0] blend;       // (2026-11-19) the blend mode rides with the texture numbers
    wire textured;  wire [7:0] texture_slot;  wire [191:0] uvs;
    wire out_valid;
    reg out_ready = 0;
    wire signed [15:0] x0, y0, x1, y1, x2, y2;
    wire [31:0] z0, z1, z2;
    wire [95:0] colour;
    wire [3:0] switches;
    wire busy;
    wire [31:0] dropped_near, dropped_far;

    projection dut (
        .clk(clk), .reset(reset), .focal(16'd738), .side_k(21'd120415), .near(32'h0001_0000),   //(a 52-degree view, as the GPU)
        .matrix_valid(matrix_valid), .matrix_ready(matrix_ready), .matrix(matrix),
        .tri_valid(tri_valid), .tri_ready(tri_ready), .corners(corners), .colour_in(colour_in),
        .switches_in(switches_in), .normals_in(90'd0), .lit_in(1'b0), .fogged_in(1'b0), .blend_in(blend_in), .textured_in(textured_in), .texture_slot_in(texture_slot_in), .uvs_in(uvs_in), .reflect_in(2'd0), .reflect_valid(1'b0), .reflect_ready(), .reflect_setup(172'd0), .lights_valid(1'b0), .lights_ready(), .lights(312'd0), .lamps_valid(1'b0), .lamps_ready(), .lamps(256'd0), .lamp_table_write(2'b00), .lamp_table_row(8'd0), .lamp_table_word(16'd0), .shine_in(2'd0), .shine_table_write(2'b00), .shine_table_row(11'd0), .shine_table_word(16'd0),
        .out_valid(out_valid), .out_ready(out_ready),
        .x0(x0), .y0(y0), .x1(x1), .y1(y1), .x2(x2), .y2(y2), .z0(z0), .z1(z1), .z2(z2),
        .colour(colour), .switches(switches), .blend(blend), .textured(textured), .texture_slot(texture_slot), .uvs(uvs), .busy(busy),
        .dropped_near(dropped_near), .dropped_too_far_out(dropped_far)
    );

    localparam N = 400;
    reg [95:0] sent [0:N-1];                  // the colours of every triangle that should come out, in order
    reg [202:0] sent_texture [0:N-1];         //   and its {blend mode, textured, slot, u and v}
    integer kept = 0, dropped_sent = 0, got = 0, wrong = 0, failures = 0, texture_wrong = 0, textured_sent = 0;

    function [31:0] q16(input integer v);      // v units in Q16.16
        q16 = v * 65536;
    endfunction

    task check(input [8*60-1:0] what, input integer got_value, input integer expected);
        if (got_value == expected) $display("  ok    %0s: %0d", what, got_value);
        else begin $display("  FAIL  %0s: got %0d, expected %0d", what, got_value, expected); failures = failures + 1; end
    endtask

    integer setup_busy = 0;
    // setup's side: take at random moments, compare each with what was sent
    always @(posedge clk) begin
        //(2026-11-17) a triangle now takes 9 moves to go in, so setup must be busy for a while now and then (as the
        //real one is, waiting for memory) or the line would never stop and the copies of advance go untested
        if (setup_busy != 0) begin setup_busy <= setup_busy - 1; out_ready <= 0; end
        else begin out_ready <= ($urandom % 3 != 0); if ($urandom % 16 == 0) setup_busy <= 8 + $urandom % 32; end
        if (out_valid && out_ready) begin
            if (colour !== sent[got]) begin
                if (wrong < 5) $display("  triangle %0d: colours %h, sent %h", got, colour, sent[got]);
                wrong = wrong + 1;
            end
            if ({blend, textured, texture_slot, uvs} !== sent_texture[got]) begin
                if (texture_wrong < 5) $display("  triangle %0d: texture numbers %h, sent %h", got, {blend, textured, texture_slot, uvs}, sent_texture[got]);
                texture_wrong = texture_wrong + 1;
            end
            got = got + 1;
        end
    end

    // (2026-11-13) projection's 6 copies of "advance" must equal the original on every tick (each group of stations
    // moves on its own copy). Counted here; stalls counted too, so the test shows the line really stopped.
    integer copy_wrong = 0, stalls = 0, gaps = 0;
    always @(posedge clk) if (!reset) begin
        if (dut.advance_c !== {8{dut.advance}}) begin
            if (copy_wrong < 5) $display("  copies of advance %b, advance %b", dut.advance_c, dut.advance);
            copy_wrong = copy_wrong + 1;
        end
        if (!dut.advance) stalls = stalls + 1;
    end

    integer i, k;
    reg [31:0] c [0:2];
    initial begin
        $display("projection colours test: %0d triangles with 3 different corner colours, every 5th dropped", N);
        repeat (3) @(posedge clk);
        reset = 0;
        // the matrix: no turn, size 1, moved 5 units away (row 2's move column = 5)
        @(posedge clk); #1;
        matrix = 0;
        matrix[0 * 32 +: 32] = q16(1);  matrix[5 * 32 +: 32] = q16(1);  matrix[10 * 32 +: 32] = q16(1);
        matrix[11 * 32 +: 32] = q16(5);
        matrix_valid = 1;
        while (!matrix_ready) begin @(posedge clk); #1; end
        @(posedge clk); #1;
        matrix_valid = 0;
        for (i = 0; i < N; i = i + 1) begin
            for (k = 0; k < 3; k = k + 1) c[k] = $urandom;
            colour_in = {c[2], c[1], c[0]};
            textured_in = $urandom;  texture_slot_in = $urandom;
            uvs_in = {$urandom, $urandom, $urandom, $urandom, $urandom, $urandom};
            blend_in = {uvs_in[77], uvs_in[142]};     // (two of the random bits just drawn: the list of triangles stays as it was)
            corners = 0;
            corners[0 * 96 +: 32] = q16(-1);  corners[0 * 96 + 32 +: 32] = q16(-1);
            corners[1 * 96 +: 32] = q16(1);   corners[1 * 96 + 32 +: 32] = q16(-1);
            corners[2 * 96 +: 32] = q16(0);   corners[2 * 96 + 32 +: 32] = q16(1);
            if (i % 5 == 4) begin
                //(clipping, 2026-11-18: ALL three corners behind the camera: nothing of it is drawn. With one
                // corner behind, as this test had it, the triangle is now cut, not dropped: projection_clip_tb)
                corners[0 * 96 + 64 +: 32] = q16(-10);  corners[1 * 96 + 64 +: 32] = q16(-10);
                corners[2 * 96 + 64 +: 32] = q16(-10);
                dropped_sent = dropped_sent + 1;
            end else begin
                sent[kept] = colour_in;
                sent_texture[kept] = {blend_in, textured_in, texture_slot_in, uvs_in};
                textured_sent = textured_sent + textured_in;
                kept = kept + 1;
            end
            tri_valid = 1;
            @(posedge clk);
            while (!tri_ready) @(posedge clk);
            #1;
            // (2026-11-13) a pause after 1 triangle in 3, 1 - 6 ticks: empty stations between triangles, as in a real
            // frame (fed back to back only, a copy of "advance" one tick late went unnoticed)
            if ($urandom % 3 == 0) begin
                tri_valid = 0;
                gaps = gaps + 1;
                repeat (1 + $urandom % 6) @(posedge clk);
                #1;
            end
        end
        tri_valid = 0;
        repeat (400) @(posedge clk);
        $display("Results:");
        check("triangles out", got, kept);
        check("triangles with the wrong colours", wrong, 0);
        check("wrong texture numbers (textured, slot, u, v)", texture_wrong, 0);
        if (textured_sent < 50 || textured_sent > kept - 50) begin $display("  FAIL  too few textured or plain triangles"); failures = failures + 1; end
        else $display("  ok    kept triangles that were textured: %0d of %0d", textured_sent, kept);
        check("triangles gone (wholly behind the camera)", dropped_near, dropped_sent);
        check("ticks where a copy of advance differs from it", copy_wrong, 0);
        if (stalls == 0) begin $display("  FAIL  the line never stopped: the copies were not tested"); failures = failures + 1; end
        else $display("  ok    ticks the line stopped (the copies tested through them): %0d", stalls);
        if (gaps == 0) begin $display("  FAIL  no pauses between triangles"); failures = failures + 1; end
        else $display("  ok    pauses between triangles: %0d", gaps);
        $display("");
        if (failures == 0) $display("PASSED: every check is right");
        else               $display("FAILED: %0d check(s) wrong", failures);
        $finish;
    end

endmodule
