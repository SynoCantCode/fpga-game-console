// raster_texture_tb.v: the raster's TEXTURE LANE (textures step 5). raster_texture_check.py makes
// build/raster_texture/triangles.hex (triangles as card prep hands them over: a box, the depth plane, the U and V
// planes, the texture's numbers; many back to back, so several triangles are in the lane at once). This bench hands
// them to the raster and writes every quad that leaves on the texture outputs (tex_drawn not 0) to
// build/raster_texture/quads.hex; the same Python then checks every one against its model.
// WHICH SAMPLE POINTS ARE INSIDE: each triangle's "inside" mask (8 bits, one a slot) says. The bench makes edge 0 do
// it: its value at the quad is 0 and each slot's offset is 0 (inside) or -1 (outside). The depth memory here answers
// 0 and the depth test is off: every inside sample is drawn.
// THE BLEND MODE (2026-11-19): each triangle's colour's low byte is its texture slot and its blend mode is the slot's
// low 2 bits; every quad that comes out must carry the mode of ITS triangle: = its colour's low 2 bits (the colour
// waits beside it), and for a textured quad = its slot's low 2 bits (the slot comes through the texture list).
`timescale 1ns / 1ps
module raster_texture_tb;

localparam TRIANGLES = 700;
localparam SLOTS = 8;

reg clk = 0;
always #5 clk = ~clk;
reg reset = 1;

reg [304:0] triangles [0:TRIANGLES-1];
reg [304:0] t = 0;
reg tri_valid = 0;
wire tri_ready, busy;

wire [SLOTS-1:0] tex_drawn;
wire [9:0] tex_quad;
wire tex_textured;
wire [7:0] tex_slot;
wire [31:0] tex_colour;
wire [1:0] tex_blend;
wire [3:0] tex_level;
wire [87:0] tex_pu, tex_pv;
wire [9:0] draw_read_quad, draw_write_quad, colour_write_quad;
wire [SLOTS-1:0] colour_write_enable, depth_write_enable;
wire [SLOTS*32-1:0] draw_write_colour, draw_write_depth;

//edge 0's offset for each slot: 0 = inside, -1 = outside (edges 1 and 2: always inside)
wire [3*SLOTS*28-1:0] slot_edge;
genvar gs;
generate
    for (gs = 0; gs < SLOTS; gs = gs + 1) begin : edge_0
        assign slot_edge[gs * 28 +: 28] = t[293 + gs] ? 28'd0 : 28'hFFFFFFF;
    end
endgenerate
assign slot_edge[3*SLOTS*28-1:SLOTS*28] = {2*SLOTS*28{1'b0}};

// PAUSE (2026-11-17): with -DPAUSES the walker is paused at random, in moods (rarely, half the time, long stops).
// What is drawn must be the same as without: a pause only moves quads later.
reg pause = 0;
`ifdef PAUSES
integer pause_mood = 0, pause_clock = 0, paused_clocks = 0;
//(changed right after the rising edge, like every input the bench drives: steady for the whole clock)
always @(posedge clk) begin
    pause_clock = pause_clock + 1;
    if (pause_clock % 400 == 0) pause_mood = $random & 3;
    case (pause_mood)
        0: pause <= (($random & 15) == 0);
        1: pause <= $random;
        2: pause <= ((pause_clock % 64) < 40);
        default: pause <= (($random & 3) != 0);
    endcase
    if (pause) paused_clocks = paused_clocks + 1;
end
`endif
// (2026-11-21) the texture lane's numbers, as card prep makes them: {-q, q, A + B}, q = (A + B) / 4 rounded down
    function [80:0] lane_of(input [26:0] ta, input [26:0] tb);
        reg signed [27:0] both;
        reg [26:0] q;
        begin
            both = $signed(ta) + $signed(tb);
            q = {both[27], both[27:2]};
            lane_of = {-q, q, both[26:0]};
        end
    endfunction
raster dut (
    .clk(clk), .reset(reset),
    .tri_valid(tri_valid), .tri_ready(tri_ready), .pause(pause),
    .box_qx0(t[4:0]), .box_qx1(t[9:5]), .box_qy0(t[14:10]), .box_qy1(t[19:15]),
    .e0(40'sd0), .e1(40'sd1000), .e2(40'sd1000),                 //(edge 0: the slots' offsets above decide)
    .a0(40'sd0), .a1(40'sd0), .a2(40'sd0), .b0(40'sd0), .b1(40'sd0), .b2(40'sd0),
    .z(t[51:20]), .za(t[83:52]), .zb(t[115:84]),
    .colour({24'hFF1234, t[124:117]}), .smooth(1'b0), .blend(t[118:117]),
    .fogged(1'b0), .fog_colour(24'd0), .fog_table_write(1'b0), .fog_table_row(8'd0), .fog_table_word(16'd0),
    .colour_p(128'd0), .colour_pa(128'd0), .colour_pb(128'd0),
    .depth_test(1'b0), .depth_write(1'b0), .colour_write(1'b1),
    .slot_edge(slot_edge), .slot_depth({SLOTS*32{1'b0}}),
    .textured(t[116]), .texture_slot(t[124:117]), .texture_shift(t[129:125]), .texture_steep(t[130]),
    .tex_u(t[157:131]), .tex_v(t[184:158]),
    .tex_ua(t[211:185]), .tex_ub(t[238:212]), .tex_va(t[265:239]), .tex_vb(t[292:266]),
    //(2026-11-21, the speed-ups: on; the reaches are the edge values themselves (no group is ever outside: the slots'
    // offsets above don't follow a and b), no depth test: nothing is skipped)
    .g0(40'sd0), .g1(40'sd1000), .g2(40'sd1000), .z_reach(32'd0), .z_safe(1'b0),
    .tex_lane({lane_of(t[265:239], t[292:266]), lane_of(t[211:185], t[238:212])}),
    .first_bits({({1'b0, t[4:0]} + 6'd3 < {1'b0, t[9:5]}), (t[1:0] == 2'd0), 3'b000}), .speed_a(1'b1), .speed_b(1'b1), .swap(1'b0),
    .busy(busy),
    .tex_drawn(tex_drawn), .tex_quad(tex_quad), .tex_colour(tex_colour), .tex_blend(tex_blend), .tex_textured(tex_textured), .tex_slot(tex_slot),
    .tex_level(tex_level), .tex_pu(tex_pu), .tex_pv(tex_pv),
    .draw_read_quad(draw_read_quad), .draw_read_depth({SLOTS*32{1'b0}}),
    .draw_write_quad(draw_write_quad), .colour_write_quad(colour_write_quad),
    .colour_write_enable(colour_write_enable), .depth_write_enable(depth_write_enable),
    .draw_write_colour(draw_write_colour), .draw_write_depth(draw_write_depth)
);

integer file, n, g, quads = 0, blend_wrong = 0;
always @(posedge clk)
    if (!reset && tex_drawn !== {SLOTS{1'b0}}) begin
        if (tex_blend !== tex_colour[1:0] || tex_colour[31:8] !== 24'hFF1234 || (tex_textured && tex_blend !== tex_slot[1:0])) begin
            blend_wrong = blend_wrong + 1;
            if (blend_wrong <= 5) $display("FAIL: quad %0d: blend mode %b, colour %h, textured %b slot %h", quads, tex_blend, tex_colour, tex_textured, tex_slot);
        end
        $fdisplay(file, "%h", {tex_quad, tex_drawn, tex_textured, tex_slot, tex_level, tex_pv, tex_pu});
        quads = quads + 1;
    end

initial begin
    $readmemh("build/raster_texture/triangles.hex", triangles);
    file = $fopen("build/raster_texture/quads.hex", "w");
    repeat (40) @(negedge clk);              //(the lanes have no reset: let them fill with known values)
    reset = 0;
    repeat (4) @(negedge clk);
    for (n = 0; n < TRIANGLES; n = n + 1) begin
        //the gap before this triangle (0 = offered the moment the one before is taken: back to back)
        for (g = 0; g < triangles[n][304:301]; g = g + 1) @(negedge clk);
        t = triangles[n];
        tri_valid = 1;
        while (tri_ready !== 1'b1) @(negedge clk);
        @(negedge clk);                      //(taken on the tick edge in between)
        tri_valid = 0;
    end
    while (busy !== 1'b0) @(negedge clk);
    repeat (40) @(negedge clk);
    $fclose(file);
    if (blend_wrong != 0) $display("FAILED: %0d quads with another triangle's blend mode", blend_wrong);
    else if (quads > 1000) $display("PASSED: every check is right (%0d triangles handed over, %0d quads written out)", TRIANGLES, quads);
    else $display("FAILED: only %0d quads came out", quads);
    $finish;
end

endmodule
