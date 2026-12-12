// lighting_shine_tb.v (2026-11-18): lighting_lamps_tb.v WITH SHINE (make_light_shine_vectors.py; the reference is
// light_model.py's light_corner_lamps3 followed by shine_model.py's shine_corner_kind): every corner carries a shine
// kind (0 - 3); each group's 3 shine tables (512 rows each) and 3 strengths are written through the unit's
// shine_table port while the unit is empty, as its 2 lamp tables are. Corners go in back to back (one every third
// move), so each corner's highlight is worked out while its neighbours are in the shared hardware. (From:)
// lighting_lamps_tb.v (2026-11-15): lighting_tb.v WITH the 2 LAMPS on (make_light_lamp_vectors.py; the reference is
// light_model.py's light_corner_lamps2). Each corner's camera-space position is fed as it ENTERS STATION 3 (two
// moving clocks after its normal, as projection's station 2 gives it); each group's 2 lamp tables are written while
// the unit is empty. (From lighting_tb.v:)
// Test for lighting.v (the light unit) against test/lighting/light_model.py, corner for corner, bit for bit.
// The numbers come from test/lighting/make_light_vectors.py (random corners and settings, the extremes included):
// build/light/light_settings.hex, light_corners.hex, light_expected.hex.
// The line STALLS at random (advance = 0 now and then, as when setup can't take a triangle): nothing may move then.
// The settings change only when no corner is in the unit (as projection makes sure); the normal scale changes with
// every corner (it rides along).
`timescale 1ns / 1ps

module lighting_shine_tb;

    localparam MAX_GROUPS = 256, MAX_CORNERS = 65536, LATENCY = 29;   //(2026-11-18: 29 with shine; 26 since 2026-11-17: the unit shares its hardware over the moves; 24 with the lamps; 12 before)

    reg clk = 0;
    always #5 clk = ~clk;

    reg [975:0] settings [0:MAX_GROUPS-1];              //(+ the 3 strengths at bits 848 - 871)
    reg [203:0] corner_list [0:MAX_CORNERS-1];          //(+ the shine kind at bits 199 - 200)
    reg [15:0] lamp_tables [0:MAX_GROUPS*512-1];
    reg [15:0] shine_tables [0:MAX_GROUPS*1536-1];      //per group: kind 1's 512 rows, kind 2's, kind 3's
    reg [23:0] strengths = 0;
    reg [1:0] shine_in = 0;
    reg [1:0] st_write = 0;  reg [10:0] st_row = 0;  reg [15:0] st_word = 0;
    reg [31:0] expected [0:MAX_CORNERS-1];
    integer n_corners;

    reg advance = 0;
    //(2026-11-17) HOW THE UNIT IS FED NOW (as projection does it): the PHASE steps 0, 1, 2, 0, ... on every move and a
    //corner goes in on a phase-0 move only; its normal stays 3 moves; the turn comes in one ROW a move (row = phase);
    //the normal scale is given on the corner's moves 3 - 5 (two moves after the corner: scale_q0, scale_q1);
    //the position one part a move: X on the corner's move 3, Y on 4, Z on 5 (part_q1 .. part_q4)
    reg [31:0] part_in = 0, part_q1 = 0, part_q2 = 0, part_q3 = 0, part_q4 = 0;
    reg [1:0] phase = 0;
    reg [31:0] scale_now = 0, scale_q0 = 0, scale_q1 = 0;
    reg [29:0] normal_in = 0;  reg [31:0] colour_in = 0;  reg lit_in = 0;  reg [31:0] scale_in = 0;
    reg [287:0] turn = 0;  reg [23:0] ambient = 0;  reg [191:0] sun_dirs = 0;  reg [95:0] sun_cols = 0;
    wire [80:0] turn_row = {turn[(phase * 3 + 2) * 32 +: 27], turn[(phase * 3 + 1) * 32 +: 27], turn[(phase * 3) * 32 +: 27]};
    wire [31:0] colour_out;
    reg [191:0] lamp_pos = 0;  reg [47:0] lamp_cols = 0;  reg [7:0] lamp_rng = 0;
    reg [1:0] lt_write = 0;  reg [7:0] lt_row = 0;  reg [15:0] lt_word = 0;
    integer t_i;

    lighting unit (
        .clk(clk), .advance_a(advance), .advance_b(advance), .phase_in(phase),
        .normal_in(normal_in), .colour_in(colour_in), .lit_in(lit_in), .shine_in(shine_in), .normal_scale_in(scale_in),
        .turn_row(turn_row), .ambient(ambient), .sun_directions(sun_dirs), .sun_colours(sun_cols),
        .position_part(part_in), .lamp_positions(lamp_pos),
        .lamp_colours(lamp_cols), .lamp_ranges(lamp_rng), .lamp_table_write(lt_write), .lamp_table_row(lt_row),
        .lamp_table_word(lt_word),
        .shine_table_write(st_write), .shine_table_row(st_row), .shine_table_word(st_word),
        .colour_out(colour_out)
    );

    // which stations hold a real corner (the testbench's own record, moving on advance like the unit)
    reg [LATENCY:1] valid = 0;
    integer fed = 0, checked = 0, wrong = 0, stalls = 0, moved_while_stalled = 0;
    integer group, k, seed;
    reg [31:0] held_colour;

    task tick;
        begin @(posedge clk); #1; end
    endtask

    initial begin
        $readmemh("build/light/shine_settings.hex", settings);
        $readmemh("build/light/shine_corners.hex", corner_list);
        $readmemh("build/light/shine_expected.hex", expected);
        $readmemh("build/light/shine_lamp_tables.hex", lamp_tables);
        $readmemh("build/light/shine_tables.hex", shine_tables);
        n_corners = 0;
        while (n_corners < MAX_CORNERS && corner_list[n_corners] !== 204'bx) n_corners = n_corners + 1;
        $display("lighting + shine test: %0d corners", n_corners);
        seed = 1;
        group = -1;
        while (checked < n_corners) begin
            // the next corner (if any): a new settings group only once the unit is empty
            if (fed < n_corners && corner_list[fed][7:0] != group && valid != 0) begin
                // let the unit empty out first (bubbles)
                advance = 1;
            end else begin
                if (fed < n_corners && corner_list[fed][7:0] != group) begin
                    group = corner_list[fed][7:0];
                    {strengths, lamp_rng, lamp_cols, lamp_pos, sun_cols, sun_dirs, ambient, turn} = settings[group];
                    // the 2 lamp tables (the unit is empty here; nothing moves while they're written)
                    for (t_i = 0; t_i < 512; t_i = t_i + 1) begin
                        @(negedge clk); lt_write = (t_i < 256) ? 2'b01 : 2'b10; lt_row = t_i[7:0];
                        lt_word = lamp_tables[group * 512 + t_i];
                    end
                    @(negedge clk); lt_write = 2'b00;
                    // the 3 shine tables (kind = the row number's top 2 bits) and the 3 strengths
                    for (t_i = 0; t_i < 1536; t_i = t_i + 1) begin
                        @(negedge clk); st_write = 2'b01; st_row = t_i[10:0] + 11'd512;
                        st_word = shine_tables[group * 1536 + t_i];
                    end
                    for (t_i = 1; t_i < 4; t_i = t_i + 1) begin
                        @(negedge clk); st_write = 2'b10; st_row = {t_i[1:0], 9'd0};
                        st_word = {8'd0, strengths[(t_i - 1) * 8 +: 8]};
                    end
                    @(negedge clk); st_write = 2'b00;
                end
                advance = ($random(seed) & 7) != 0;               // a stall about 1 tick in 8
            end
            if (!advance) begin
                // a stall: the output must not change
                stalls = stalls + 1;
                held_colour = colour_out;
                tick;
                if (colour_out !== held_colour) moved_while_stalled = moved_while_stalled + 1;
            end else begin
                // feed a corner if it belongs to the current group (on a phase-0 move only), else a bubble
                colour_in = 0; lit_in = 0; shine_in = 0;           // (read on the corner's move 1 only)
                part_in = part_q1; part_q1 = part_q2; part_q2 = part_q3; part_q3 = part_q4; part_q4 = 0;
                if (phase == 0 && fed < n_corners && corner_list[fed][7:0] == group) begin
                    {normal_in, colour_in, lit_in, scale_now} = corner_list[fed][102:8];
                    shine_in = corner_list[fed][200:199];
                    {part_q4, part_q3, part_q2} = corner_list[fed][198:103];   // Z, Y, X: on its moves 5, 4, 3
                    valid = {valid[LATENCY-1:1], 1'b1};
                    fed = fed + 1;
                end else begin
                    if (phase == 0) begin normal_in = 0; scale_now = 0; end    // (a corner's normal stays 3 moves)
                    valid = {valid[LATENCY-1:1], 1'b0};
                end
                scale_in = scale_q1; scale_q1 = scale_q0; scale_q0 = scale_now;
                tick;
                phase = (phase == 2) ? 0 : phase + 1;
                // what left the unit on this tick (the corner's move 29)
                if (valid[LATENCY]) begin
                    if (colour_out !== expected[checked]) begin
                        wrong = wrong + 1;
                        if (wrong <= 10) $display("  WRONG corner %0d: got %h, the reference says %h", checked, colour_out,
                                                  expected[checked]);
                    end
                    checked = checked + 1;
                end
            end
        end
        $display("  corners checked: %0d, wrong: %0d", checked, wrong);
        $display("  stalls: %0d, the output changed during a stall: %0d", stalls, moved_while_stalled);
        if (checked == n_corners && n_corners > 0 && wrong == 0 && moved_while_stalled == 0 && stalls > 100)
            $display("PASSED: every check is right");
        else
            $display("FAILED");
        $finish;
    end

endmodule
