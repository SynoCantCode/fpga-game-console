// projection_lamps_tb.v (2026-11-15): projection_lights_tb.v WITH THE 2 LAMPS: LAMPS records (kind 7, held until
// projection takes them: only with the light unit empty) and lamp-table rows (kind E, written through the table port
// only while projection is empty); every colour vs light_model.py's light_corner_lamps2 with the camera-space
// position projection works out (test/lighting/make_proj_lamp_vectors.py). (From projection_lights_tb.v:)
// projection_lights_tb.v
// Test for LIGHTING inside projection (2026-11-13): a random stream of MATRIX (with a normal scale), SUN LIGHTS and
// TRIANGLE records (lit and unlit, random normals), handed over as the command processor does (one at a time, each
// held until projection takes it), while setup takes triangles at random moments (so the line stops and starts).
// Every triangle's 3 colours must come out exactly as test/lighting/light_model.py says, with the matrix and lights
// that were in force when the triangle went in: a SUN LIGHTS must not reach corners already in the light unit, and a
// MATRIX's normal scale must ride with its corners. The numbers: test/lighting/make_proj_light_vectors.py
// (build/light/ops.hex, colours.hex). Also: no triangle dropped; SUN LIGHTS only taken while the unit is empty.
`timescale 1ns / 1ps

module projection_lamps_tb;

    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;

    localparam MAX_OPS = 20000;
    localparam LIGHT_STATIONS = 23;               // = projection.v's LIGHT_OUT (the light unit's stations; 19 with the lamps)
    reg [515:0] ops [0:MAX_OPS-1];
    reg [95:0] want [0:MAX_OPS-1];
    integer n_ops;

    reg matrix_valid = 0;  wire matrix_ready;  reg [415:0] matrix = 0;
    reg lights_valid = 0;  wire lights_ready;  reg [311:0] lights = 0;
    reg lamps_valid = 0;  wire lamps_ready;  reg [255:0] lamps = 0;
    reg [1:0] lt_write = 0;  reg [7:0] lt_row = 0;  reg [15:0] lt_word = 0;
    reg tri_valid = 0;     wire tri_ready;
    reg [287:0] corners = 0;  reg [95:0] colour_in = 0;  reg [3:0] switches_in = 0;  reg [89:0] normals_in = 0;
    reg lit_in = 0;
    wire out_valid;  reg out_ready = 0;
    wire signed [15:0] x0, y0, x1, y1, x2, y2;
    wire [31:0] z0, z1, z2;
    wire [95:0] colour;  wire [3:0] switches;  wire busy;
    wire [31:0] dropped_near, dropped_far;

    projection dut (
        .clk(clk), .reset(reset), .focal(16'd738), .side_k(21'd120415), .near(32'h0001_0000),
        .matrix_valid(matrix_valid), .matrix_ready(matrix_ready), .matrix(matrix),
        .tri_valid(tri_valid), .tri_ready(tri_ready), .corners(corners), .colour_in(colour_in),
        .switches_in(switches_in), .normals_in(normals_in), .lit_in(lit_in), .fogged_in(1'b0), .blend_in(2'd0), .textured_in(1'b0), .texture_slot_in(8'd0), .uvs_in(192'd0),
        .reflect_in(2'd0), .reflect_valid(1'b0), .reflect_ready(), .reflect_setup(172'd0), .lights_valid(lights_valid), .lights_ready(lights_ready), .lights(lights), .lamps_valid(lamps_valid), .lamps_ready(lamps_ready), .lamps(lamps), .lamp_table_write(lt_write), .lamp_table_row(lt_row), .lamp_table_word(lt_word), .shine_in(2'd0), .shine_table_write(2'b00), .shine_table_row(11'd0), .shine_table_word(16'd0),
        .out_valid(out_valid), .out_ready(out_ready),
        .x0(x0), .y0(y0), .x1(x1), .y1(y1), .x2(x2), .y2(y2), .z0(z0), .z1(z1), .z2(z2),
        .colour(colour), .switches(switches), .busy(busy),
        .dropped_near(dropped_near), .dropped_too_far_out(dropped_far)
    );

    integer got = 0, wrong = 0, lights_taken_while_busy = 0, n_tris = 0, lamps_taken_while_busy = 0, rows_written = 0;

    // setup's side: take at random moments, compare each triangle's colours
    always @(posedge clk) begin
        out_ready <= ($urandom % 3 != 0);
        if (out_valid && out_ready) begin
            if (colour !== want[got]) begin
                if (wrong < 8) $display("  WRONG triangle %0d: colours %h, the reference says %h", got, colour, want[got]);
                wrong = wrong + 1;
            end
            got = got + 1;
        end
        // a SUN LIGHTS taken while a corner is in the light unit's stations (1 - LIGHT_OUT) would be a bug
        if (lights_valid && lights_ready && (dut.full[LIGHT_STATIONS:1] != 0)) lights_taken_while_busy = lights_taken_while_busy + 1;
        if (lamps_valid && lamps_ready && (dut.full[LIGHT_STATIONS:1] != 0)) lamps_taken_while_busy = lamps_taken_while_busy + 1;
    end

    integer i, t0;
    reg [3:0] kind;
    reg [511:0] rec;
    initial begin
        $readmemh("build/light/lamp_ops.hex", ops);
        $readmemh("build/light/lamp_colours.hex", want);
        n_ops = 0;
        while (n_ops < MAX_OPS && ops[n_ops] !== 516'bx) begin
            if (ops[n_ops][3:0] == 4'h2) n_tris = n_tris + 1;
            n_ops = n_ops + 1;
        end
        $display("projection + lighting test: %0d records, %0d triangles", n_ops, n_tris);
        repeat (3) @(posedge clk);
        reset = 0;
        @(posedge clk); #1;
        for (i = 0; i < n_ops; i = i + 1) begin
            kind = ops[i][3:0];
            rec = ops[i][515:4];
            // one record at a time, held until projection takes it (as the command processor)
            if (kind == 4'h1) begin
                matrix = rec[415:0];  matrix_valid = 1;
                @(posedge clk); while (!matrix_ready) @(posedge clk); #1;
                matrix_valid = 0;
            end else if (kind == 4'h6) begin
                lights = rec[311:0];  lights_valid = 1;
                @(posedge clk); while (!lights_ready) @(posedge clk); #1;
                lights_valid = 0;
            end else if (kind == 4'h7) begin
                lamps = rec[255:0];  lamps_valid = 1;
                @(posedge clk); while (!lamps_ready) @(posedge clk); #1;
                lamps_valid = 0;
            end else if (kind == 4'hE) begin
                // a lamp-table row: only while nothing is in projection (as the program does between objects)
                while (dut.hold_full || dut.full != 0) begin @(posedge clk); #1; end
                lt_write = rec[24] ? 2'b10 : 2'b01;  lt_row = rec[23:16];  lt_word = rec[15:0];
                @(posedge clk); #1;
                lt_write = 2'b00;  rows_written = rows_written + 1;
            end else begin
                corners = rec[287:0];  colour_in = rec[383:288];  switches_in = rec[387:384];  lit_in = rec[388];
                normals_in = rec[481:392];  tri_valid = 1;
                @(posedge clk); while (!tri_ready) @(posedge clk); #1;
                tri_valid = 0;
            end
            if ($urandom % 4 == 0) begin @(posedge clk); #1; end     // now and then a gap
        end
        t0 = 0;
        while (got < n_tris && t0 < 10000) begin @(posedge clk); t0 = t0 + 1; end
        $display("  triangles out: %0d of %0d, wrong colours: %0d", got, n_tris, wrong);
        $display("  dropped (near / off the screen): %0d / %0d (should be 0 / 0)", dropped_near, dropped_far);
        $display("  SUN LIGHTS taken while a corner was in the light unit: %0d (should be 0)", lights_taken_while_busy);
        $display("  LAMPS taken while a corner was in the light unit: %0d (should be 0); table rows written: %0d", lamps_taken_while_busy, rows_written);
        if (got == n_tris && n_tris > 0 && wrong == 0 && dropped_near == 0 && dropped_far == 0 && lights_taken_while_busy == 0 && lamps_taken_while_busy == 0)
            $display("PASSED: every check is right");
        else
            $display("FAILED");
        $finish;
    end

endmodule
