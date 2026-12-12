// lighting_equal_tb.v (2026-11-17)
// IS GOWIN'S NETLIST OF THE LIGHTING UNIT THE SAME CIRCUIT AS THE VERILOG? The plain Verilog lighting and Gowin's netlist of
// it (its modules renamed with "_net" at the end by tools/part_netlist_check.py) stand side by side, get exactly the
// same inputs, and EVERY output is compared on EVERY clock (colour_out, its one output).
// This file is lighting_shine_tb.v (suns, lamps and SHINE: 52,000 corners of every shine kind; 2026-11-18, before: lighting_lamps_tb.v)
// with the netlist and the compare added by tools/make_equal_bench.py: the stimulus is that
// bench's, and its own checks still run on the Verilog; both must hold.
// 400,000 RANDOM clocks follow that bench's corners, for the compare alone (see the end).
// (2026-11-20) REFLECTIONS: the unit's reflect_u / reflect_v (reflect_uv.v inside it) are compared too, with a random
// picture frame and size (changed with the other settings in the random clocks).
// It runs only through tools/part_netlist_check.py (Verilator, two-state: every register starts at 0 in both).
// ----- the bench it was made from says: -----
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

module lighting_equal_tb;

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
    reg [143:0] rframe = {9{16'h2A5B}};  reg [3:0] rlog2s = 4'd8;     //(2026-11-20) the reflections' settings
    wire [18:0] reflect_u;
    wire [17:0] reflect_v;
    reg [1:0] rtag = 0;                       //(2026-11-21) the reflections' tag: random on every clock
    always @(negedge clk) rtag <= $urandom;

    lighting unit (
        .clk(clk), .advance_a(advance), .advance_b(advance), .phase_in(phase),
        .normal_in(normal_in), .colour_in(colour_in), .lit_in(lit_in), .shine_in(shine_in), .normal_scale_in(scale_in),
        .turn_row(turn_row), .ambient(ambient), .sun_directions(sun_dirs), .sun_colours(sun_cols),
        .position_part(part_in), .lamp_positions(lamp_pos),
        .lamp_colours(lamp_cols), .lamp_ranges(lamp_rng), .lamp_table_write(lt_write), .lamp_table_row(lt_row),
        .lamp_table_word(lt_word),
        .shine_table_write(st_write), .shine_table_row(st_row), .shine_table_word(st_word),
        .reflect_frame(rframe), .reflect_log2s(rlog2s), .reflect_tag(rtag),
        .colour_out(colour_out), .reflect_u(reflect_u), .reflect_v(reflect_v)
    );

    // (2026-11-17, the equal bench) random bits at a random size: all "bits" of them, or shifted down with or without
    // the sign, or 0: so small and big numbers of both signs meet in the multipliers
    function [63:0] sized(input integer bits);
        reg [63:0] w;
        integer kind, by;
        begin
            w = {$urandom, $urandom} >> (64 - bits);
            kind = $urandom % 8;  by = $urandom % bits;
            if (kind == 0) w = 0;
            else if (kind < 4) w = w >> by;
            else if (kind < 7) w = (w >> by) | (w[bits - 1] ? ~(64'd0) << (bits - by) : 64'd0);
            sized = w;
        end
    endfunction
    integer fuzz_i;
    //===== GOWIN'S NETLIST of the same part: the same inputs, its outputs on wires of their own (n_...) =====
    wire [31:0] n_colour_out;
    wire [18:0] n_reflect_u;
    wire [17:0] n_reflect_v;
    lighting_net unit_net (.clk(clk), .phase_in(phase), .advance_a(advance), .advance_b(advance),
        .normal_in(normal_in), .colour_in(colour_in), .lit_in(lit_in), .shine_in(shine_in), .normal_scale_in(scale_in),
        .turn_row(turn_row), .ambient(ambient), .sun_directions(sun_dirs), .sun_colours(sun_cols),
        .position_part(part_in), .lamp_positions(lamp_pos), .lamp_colours(lamp_cols), .lamp_ranges(lamp_rng),
        .lamp_table_write(lt_write), .lamp_table_row(lt_row), .lamp_table_word(lt_word),
        .shine_table_write(st_write), .shine_table_row(st_row), .shine_table_word(st_word),
        .reflect_frame(rframe), .reflect_log2s(rlog2s), .reflect_tag(rtag),
        .colour_out(n_colour_out), .reflect_u(n_reflect_u), .reflect_v(n_reflect_v));

    //===== THE COMPARE: every output, on every clock =====
    integer equal_clocks = 0, different_clocks = 0;
    reg own_passed = 0;                       //the bench's own checks (on the Verilog) passed
    reg different_now;
    //(compared once the line has moved 32 times: everything in it then came in through the inputs. What the
    // stations hold at power-up is not the same in the two, see tools/equal_bench_edits.py; never a valid entry)
    integer moves_seen = 0;
    wire line_flushed = (moves_seen >= 32);
    always @(posedge clk) begin
        if (line_flushed) equal_clocks = equal_clocks + 1;
        different_now = 0;
        if (line_flushed && colour_out !== n_colour_out) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, colour_out: Verilog %h, netlist %h", $time, colour_out, n_colour_out);
        end
        //(the reflections' u, v: once the line has moved 40 times, past its 35 moves)
        if (moves_seen >= 40 && {reflect_v, reflect_u} !== {n_reflect_v, n_reflect_u}) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, reflect u, v: Verilog %0d %0d, netlist %0d %0d", $time,
                                               reflect_u, reflect_v, n_reflect_u, n_reflect_v);
        end
        if (advance) moves_seen = moves_seen + 1;
        if (different_now) different_clocks = different_clocks + 1;
    end
    final begin
        $display("Results: %0d clocks compared (3 outputs each)", equal_clocks);
        $display("  clocks where an output is different: %0d", different_clocks);
        if (different_clocks == 0 && own_passed && equal_clocks > 1000) $display("PASSED: every check is right");
        else $display("FAILED");
    end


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
        $display("lighting test: %0d corners", n_corners);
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
            begin own_passed = 1; $display("the Verilog's own checks passed"); end
        else
            $display("the Verilog's own checks: WRONG");

        // ---- (2026-11-17, the equal bench) MORE STIMULUS, for the compare alone (the Verilog is the model; none of
        // it is checked against light_model.py): 400,000 clocks of random
        // normals, colours, scales and position parts at every size; the turn, the suns and the lamps changed 1 clock
        // in 64; the lamps' tables written 1 clock in 16; stops 1 clock in 8; the phase steps 0, 1, 2 on every move as
        // projection's does (1 clock in 256 it jumps to any of 0 - 3).

        for (fuzz_i = 0; fuzz_i < 400000; fuzz_i = fuzz_i + 1) begin
            @(posedge clk); #1;
            if (advance) phase = (phase == 2) ? 0 : phase + 1;
            if ($urandom % 256 == 0) phase = $urandom;
            advance = ($urandom % 8 != 0);
            normal_in = $urandom;  colour_in = $urandom;  lit_in = ($urandom % 4 != 0);  scale_in = sized(32);
            part_in = sized(32);
            if ($urandom % 64 == 0) begin
                for (t_i = 0; t_i < 9; t_i = t_i + 1) turn[t_i * 32 +: 32] = sized(32);
                ambient = $urandom;  sun_dirs = {6{$urandom}};  sun_cols = {$urandom, $urandom, $urandom};
                for (t_i = 0; t_i < 6; t_i = t_i + 1) lamp_pos[t_i * 32 +: 32] = sized(32);
                lamp_cols = {$urandom, $urandom};  lamp_rng = $urandom;
                for (t_i = 0; t_i < 9; t_i = t_i + 1) rframe[t_i * 16 +: 16] = sized(16);      //(2026-11-20)
                rlog2s = 3 + $urandom % 8;
            end
            lt_write = ($urandom % 16 == 0) ? 1 + $urandom % 3 : 0;  lt_row = $urandom;  lt_word = $urandom;
            // (2026-11-18, shine) a random shine kind with every corner; a shine table row or a strength written 1 clock
            // in 16. The line stands still on a clock that writes a table row: the table's memory has two places
            // (texel_ram.v's rule: never read an address in the clock the other place writes it), and the program
            // only writes it while no lit triangle is being drawn.
            shine_in = $urandom;
            st_write = ($urandom % 16 == 0) ? 1 + $urandom % 2 : 0;  st_row = $urandom;  st_word = $urandom;
            if (st_write[0]) advance = 0;
        end
        $finish;
    end

endmodule
