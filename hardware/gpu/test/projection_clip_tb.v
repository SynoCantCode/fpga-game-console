// projection_clip_tb.v (2026-11-18)
// PROJECTION WITH CLIPPING: a random stream of MATRIX, SUN LIGHTS and TRIANGLE records (test/projection_clip_check.py
// make: triangles far away, across the near limit, across the side limits, wholly outside, huge, beyond 2^36; lit
// and unlit, fogged, textured), handed over as the command processor does, while setup takes triangles at random
// moments with busy stretches (so the line stops, also while pieces are coming round).
// The bench only RECORDS; the Python check then compares with the models (the matrix, clip_model.py, the divide):
//   build/projection_clip/collected.hex   every triangle's 3 lit colours as they reach the collector
//   build/projection_clip/out.hex         every triangle handed to setup: x, y, depth, colours, switches, fogged,
//                                         textured, slot, u, v, the blend mode (2026-11-19)
// It checks itself: the copies of "advance" always equal it; HOLD's corner is 0 whenever a corner comes back from the
// clipper (the re-entry relies on it); no triangle is taken while "diverting"; everything is empty at the end.
`timescale 1ns / 1ps

module projection_clip_tb;

    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;

    localparam MAX_OPS = 40000;
    reg [699:0] ops [0:MAX_OPS-1];
    integer n_ops;

    reg matrix_valid = 0;  wire matrix_ready;  reg [415:0] matrix = 0;
    reg lights_valid = 0;  wire lights_ready;  reg [311:0] lights = 0;
    reg tri_valid = 0;     wire tri_ready;
    reg [287:0] corners = 0;  reg [95:0] colour_in = 0;  reg [3:0] switches_in = 0;  reg [89:0] normals_in = 0;
    reg lit_in = 0, fogged_in = 0, textured_in = 0;
    reg [1:0] blend_in = 0;  wire [1:0] blend;       // (2026-11-19) the blend mode: through the clipper with the pieces
    reg [7:0] texture_slot_in = 0;
    reg [191:0] uvs_in = 0;
    wire out_valid;  reg out_ready = 0;
    wire signed [15:0] x0, y0, x1, y1, x2, y2;
    wire [31:0] z0, z1, z2;
    wire [95:0] colour;  wire [3:0] switches;  wire fogged, textured;  wire [7:0] texture_slot;  wire [191:0] uvs;
    wire busy;
    wire [31:0] dropped_near, dropped_far, clip_lost;

    projection dut (
        .clk(clk), .reset(reset), .focal(16'd738), .near(32'd19661), .side_k(21'd120415),
        .matrix_valid(matrix_valid), .matrix_ready(matrix_ready), .matrix(matrix),
        .tri_valid(tri_valid), .tri_ready(tri_ready), .corners(corners), .colour_in(colour_in),
        .switches_in(switches_in), .normals_in(normals_in), .lit_in(lit_in), .fogged_in(fogged_in),
        .blend_in(blend_in), .textured_in(textured_in), .texture_slot_in(texture_slot_in), .uvs_in(uvs_in),
        .reflect_in(2'd0), .reflect_valid(1'b0), .reflect_ready(), .reflect_setup(172'd0), .lights_valid(lights_valid), .lights_ready(lights_ready), .lights(lights),
        .lamps_valid(1'b0), .lamps_ready(), .lamps(256'd0),
        .lamp_table_write(2'b00), .lamp_table_row(8'd0), .lamp_table_word(16'd0), .shine_in(2'd0), .shine_table_write(2'b00), .shine_table_row(11'd0), .shine_table_word(16'd0),
        .out_valid(out_valid), .out_ready(out_ready),
        .x0(x0), .y0(y0), .x1(x1), .y1(y1), .x2(x2), .y2(y2), .z0(z0), .z1(z1), .z2(z2),
        .colour(colour), .switches(switches), .blend(blend), .fogged(fogged), .textured(textured), .texture_slot(texture_slot),
        .uvs(uvs), .busy(busy),
        .dropped_near(dropped_near), .dropped_too_far_out(dropped_far), .clip_lost(clip_lost)
    );

    integer f_out, f_collected;
    integer got = 0, collected = 0, stalls = 0, setup_busy = 0;
    integer copies_differ = 0, hold_not_zero = 0, taken_while_diverting = 0, diverting_clocks = 0, most_waiting = 0;
    always @(posedge clk) begin
        // setup's side: takes at random moments, busy for a while now and then
        if (setup_busy != 0) begin setup_busy <= setup_busy - 1; out_ready <= 0; end
        else begin out_ready <= ($urandom % 3 != 0); if ($urandom % 24 == 0) setup_busy <= 8 + $urandom % 60; end
        if (!reset) begin
            if (out_valid && out_ready) begin
                $fwrite(f_out, "%h\n", {blend, uvs, texture_slot, textured, fogged, switches, colour, z2, z1, z0, y2, x2, y1, x1, y0, x0});
                got = got + 1;
            end
            if (out_valid && !out_ready) stalls = stalls + 1;
            // a triangle from the command processor reaches the collector: its three lit colours
            if (dut.advance && dut.last_corner && !dut.re_last) begin
                $fwrite(f_collected, "%h\n", {dut.colour_last, dut.c_colour1, dut.c_colour0});
                collected = collected + 1;
            end
            if (dut.advance_c !== {8{dut.advance}}) copies_differ = copies_differ + 1;
            if (dut.re_sel && dut.hold_corners !== 288'd0) hold_not_zero = hold_not_zero + 1;
            if (tri_valid && tri_ready && dut.diverting) taken_while_diverting = taken_while_diverting + 1;
            if (dut.diverting) diverting_clocks = diverting_clocks + 1;
            if (dut.clip.q_count > most_waiting) most_waiting = dut.clip.q_count;
        end
    end

    integer i, t0, n_tris = 0;
    reg [3:0] kind;
    reg [695:0] rec;
    initial begin
        $readmemh("build/projection_clip/ops.hex", ops);
        f_out = $fopen("build/projection_clip/out.hex", "w");
        f_collected = $fopen("build/projection_clip/collected.hex", "w");
        n_ops = 0;
        while (n_ops < MAX_OPS && ops[n_ops] !== 700'bx) begin
            if (ops[n_ops][3:0] == 4'h2) n_tris = n_tris + 1;
            n_ops = n_ops + 1;
        end
        $display("projection + clipping test: %0d records, %0d triangles", n_ops, n_tris);
        repeat (3) @(posedge clk);
        reset = 0;
        @(posedge clk); #1;
        for (i = 0; i < n_ops; i = i + 1) begin
            kind = ops[i][3:0];
            rec = ops[i][699:4];
            if (kind == 4'h1) begin
                matrix = rec[415:0];  matrix_valid = 1;
                @(posedge clk); while (!matrix_ready) @(posedge clk); #1;
                matrix_valid = 0;
            end else if (kind == 4'h6) begin
                lights = rec[311:0];  lights_valid = 1;
                @(posedge clk); while (!lights_ready) @(posedge clk); #1;
                lights_valid = 0;
            end else begin
                corners = rec[287:0];  colour_in = rec[383:288];  switches_in = rec[387:384];  lit_in = rec[388];
                normals_in = rec[481:392];  fogged_in = rec[482];  textured_in = rec[483];  texture_slot_in = rec[491:484];
                uvs_in = rec[683:492];  blend_in = rec[685:684];  tri_valid = 1;
                @(posedge clk); while (!tri_ready) @(posedge clk); #1;
                tri_valid = 0;
            end
            if ($urandom % 4 == 0) begin repeat ($urandom % 8) @(posedge clk); #1; end     // now and then a gap
        end
        t0 = 0;
        while (busy && t0 < 200000) begin @(posedge clk); t0 = t0 + 1; end
        repeat (20) @(posedge clk);
        $fclose(f_out);  $fclose(f_collected);
        $display("  triangles in %0d, at the collector %0d, to setup %0d; clocks the line stopped %0d; clocks diverting %0d; the most triangles waiting in the clipper %0d",
                 n_tris, collected, got, stalls, diverting_clocks, most_waiting);
        $display("  clocks a copy of advance differed %0d, HOLD not 0 at a re-entry %0d, a triangle taken while diverting %0d (should be 0, 0, 0)",
                 copies_differ, hold_not_zero, taken_while_diverting);
        $display("COUNTS near %0d side %0d lost %0d overflowed %0d busy %0d", dropped_near, dropped_far, clip_lost,
                 dut.clip_overflowed, busy);
        if (collected == n_tris && copies_differ == 0 && hold_not_zero == 0 && taken_while_diverting == 0 && !busy && stalls > 100)
            $display("PASSED: every check is right");
        else
            $display("FAILED");
        $finish;
    end

endmodule
