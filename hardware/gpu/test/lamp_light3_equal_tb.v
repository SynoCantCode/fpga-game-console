// lamp_light3_equal_tb.v (2026-11-17)
// IS GOWIN'S NETLIST OF ONE LAMP'S LIGHT THE SAME CIRCUIT AS THE VERILOG? The plain Verilog lamp_light3 and Gowin's netlist of
// it (its modules renamed with "_net" at the end by tools/part_netlist_check.py) stand side by side, get exactly the
// same inputs, and EVERY output is compared on EVERY clock (the 3 amounts and valid_out).
// This file is lamp_light3_tb.v with the netlist and the compare added by tools/make_equal_bench.py: the stimulus is that
// bench's, and its own checks still run on the Verilog; both must hold.
// 300,000 RANDOM clocks follow that bench's corners, for the compare alone (see the end).
// It runs only through tools/part_netlist_check.py (Verilator, two-state: every register starts at 0 in both).
// ----- the bench it was made from says: -----
`timescale 1ns/1ps
// lamp_light3_tb.v (2026-11-15): lamp_light_tb.v for lamp_light3.v (lamps math v3) vs light_model.py v3
// enters at station 1 and the normal TWO moving clocks later (as the light unit will feed them); the lamp's settings and
// table change only with nothing in flight; the line stops at random. Vectors: make_lamp_light_vectors.py.
module lamp_light3_equal_tb;
    reg clk = 0; always #5 clk = !clk;
    reg advance = 0, valid_in = 0, table_write = 0;
    reg [31:0] cx = 0, cy = 0, cz = 0, lx = 0, ly = 0, lz = 0; reg [15:0] nx = 0, ny = 0, nz = 0;
    function [8:0] amount9(input [7:0] v); amount9 = {1'b0, v} + {8'd0, v[7]}; endfunction  //(2026-12-04) as lighting.v
    reg [23:0] colour = 0; reg [3:0] range = 0; reg [7:0] table_row = 0; reg [15:0] table_word = 0;
    wire [22:0] ar, ag, ab; wire valid_out;
    // (2026-11-18, shine) the new input (0 in the bench's own checks, random after) and the new outputs
    reg keep_x = 0;
    wire [15:0] dir_x, dir_y, dir_z;  wire [14:0] facing;  wire facing_round;  wire [8:0] fade_late;
    lamp_light3 dut (.clk(clk), .advance(advance), .valid_in(valid_in), .corner_x(cx), .corner_y(cy), .corner_z(cz),
        .normal_x(nx), .normal_y(ny), .normal_z(nz), .keep_normal_x(keep_x), .lamp_x(lx), .lamp_y(ly), .lamp_z(lz),
        .lamp_amount({amount9(colour[23:16]), amount9(colour[15:8]), amount9(colour[7:0])}),
        .range(range), .table_write(table_write), .table_which(which_w), .read_which(which_r), .table_row(table_row), .table_word(table_word),
        .amount_red(ar), .amount_green(ag), .amount_blue(ab), .valid_out(valid_out),
        .direction_x(dir_x), .direction_y(dir_y), .direction_z(dir_z), .facing(facing), .facing_round(facing_round), .fade_late(fade_late));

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
    reg which_w = 0, which_r = 0;             //(which lamp's table: lamp 0 in the bench's own checks, both after)
    //===== GOWIN'S NETLIST of the same part: the same inputs, its outputs on wires of their own (n_...) =====
    wire [22:0] n_amount_red;
    wire [22:0] n_amount_green;
    wire [22:0] n_amount_blue;
    wire  n_valid_out;
    wire [15:0] n_dir_x, n_dir_y, n_dir_z;  wire [14:0] n_facing;  wire n_facing_round;  wire [8:0] n_fade_late;
    lamp_light3_net dut_net (.clk(clk), .advance(advance), .valid_in(valid_in), .corner_x(cx), .corner_y(cy),
        .corner_z(cz), .normal_x(nx), .normal_y(ny), .normal_z(nz), .keep_normal_x(keep_x), .lamp_x(lx), .lamp_y(ly), .lamp_z(lz),
        .lamp_amount({amount9(colour[23:16]), amount9(colour[15:8]), amount9(colour[7:0])}), .range(range), .table_write(table_write), .table_which(which_w), .read_which(which_r),
        .table_row(table_row), .table_word(table_word), .amount_red(n_amount_red), .amount_green(n_amount_green),
        .amount_blue(n_amount_blue), .valid_out(n_valid_out),
        .direction_x(n_dir_x), .direction_y(n_dir_y), .direction_z(n_dir_z), .facing(n_facing), .facing_round(n_facing_round),
        .fade_late(n_fade_late));

    //===== THE COMPARE: every output, on every clock =====
    integer equal_clocks = 0, different_clocks = 0;
    reg own_passed = 0;                       //the bench's own checks (on the Verilog) passed
    reg different_now;
    //(compared once the line has moved 24 times: everything in it then came in through the inputs. What the
    // stations hold at power-up is not the same in the two, see tools/equal_bench_edits.py; never a valid entry)
    integer moves_seen = 0;
    wire line_flushed = (moves_seen >= 24);
    always @(posedge clk) begin
        if (line_flushed) equal_clocks = equal_clocks + 1;
        different_now = 0;
        if (line_flushed && ar !== n_amount_red) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, amount_red: Verilog %h, netlist %h", $time, ar, n_amount_red);
        end
        if (line_flushed && ag !== n_amount_green) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, amount_green: Verilog %h, netlist %h", $time, ag, n_amount_green);
        end
        if (line_flushed && ab !== n_amount_blue) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, amount_blue: Verilog %h, netlist %h", $time, ab, n_amount_blue);
        end
        if (line_flushed && valid_out !== n_valid_out) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, valid_out: Verilog %h, netlist %h", $time, valid_out, n_valid_out);
        end
        if (advance) moves_seen = moves_seen + 1;
        // (2026-11-18, shine) the direction, the facing with its rounding bit, the late fade
        if (line_flushed && {dir_x, dir_y, dir_z, facing, facing_round, fade_late} !== {n_dir_x, n_dir_y, n_dir_z, n_facing, n_facing_round, n_fade_late}) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, direction / facing / fade_late: Verilog %h, netlist %h", $time,
                {dir_x, dir_y, dir_z, facing, facing_round, fade_late}, {n_dir_x, n_dir_y, n_dir_z, n_facing, n_facing_round, n_fade_late});
        end
        if (different_now) different_clocks = different_clocks + 1;
    end
    final begin
        $display("Results: %0d clocks compared (10 outputs each)", equal_clocks);
        $display("  clocks where an output is different: %0d", different_clocks);
        if (different_clocks == 0 && own_passed && equal_clocks > 1000) $display("PASSED: every check is right");
        else $display("FAILED");
    end

    localparam MAX = 64;
    reg [15:0] qn [0:MAX-1][0:2];          // each corner's normal, to give two moving clocks after its position
    reg [22:0] want [0:MAX-1][0:2];
    reg qv [0:MAX-1];
    integer fd, r, sent = 0, got = 0, moves = 0, bad = 0, lit = 0, seed = 17, i;
    reg [7:0] c; reg [31:0] a1, a2, a3; reg [23:0] a4; reg [15:0] b1, b2, b3; reg [22:0] e1, e2, e3;
    // one clock; put_corner: whether a new corner enters on it (if it moves)
    task tick(input put_corner); begin
        @(negedge clk);
        advance = put_corner ? 1'b1 : (($random(seed) & 3) != 0);
        valid_in = put_corner;
        if (advance) begin
            // the normal of the corner that entered two MOVES ago (moves counts the moving clocks)
            if (moves >= 2 && qv[(moves - 2) % MAX]) begin
                nx = qn[(moves - 2) % MAX][0]; ny = qn[(moves - 2) % MAX][1]; nz = qn[(moves - 2) % MAX][2];
            end
            qv[moves % MAX] = put_corner;
            if (put_corner) begin qn[moves % MAX][0] = b1; qn[moves % MAX][1] = b2; qn[moves % MAX][2] = b3;
                want[sent % MAX][0] = e1; want[sent % MAX][1] = e2; want[sent % MAX][2] = e3;
                cx = a1; cy = a2; cz = a3; sent = sent + 1; end
        end
        @(posedge clk); #1;
        if (advance) begin
            moves = moves + 1;
            if (valid_out) begin
                if ({ar, ag, ab} !== {want[got % MAX][0], want[got % MAX][1], want[got % MAX][2]}) begin
                    bad = bad + 1;
                    if (bad <= 5) $display("  corner %0d: got %0d %0d %0d, want %0d %0d %0d", got, ar, ag, ab,
                                           want[got % MAX][0], want[got % MAX][1], want[got % MAX][2]);
                end
                if (want[got % MAX][0] != 0 || want[got % MAX][1] != 0 || want[got % MAX][2] != 0) lit = lit + 1;
                got = got + 1;
            end
        end
    end endtask
    task drain; begin while (got < sent) tick(0); repeat (3) tick(0); end endtask
    initial begin
        for (i = 0; i < MAX; i = i + 1) qv[i] = 0;
        fd = $fopen("build/light/lamp_light3_vectors.txt", "r");
        while (!$feof(fd)) begin
            r = $fscanf(fd, "%c", c);
            if (c == "W") begin
                r = $fscanf(fd, " %h %h\n", a1, a2);
                if (sent != got) drain;
                @(negedge clk); advance = 0; table_write = 1; table_row = a1[7:0]; table_word = a2[15:0];
                @(negedge clk); table_write = 0;
            end else if (c == "L") begin
                r = $fscanf(fd, " %h %h %h %h %h\n", a1, a2, a3, a4, e1);
                if (sent != got) drain;
                lx = a1; ly = a2; lz = a3; colour = a4; range = e1[3:0];
            end else if (c == "C") begin
                r = $fscanf(fd, " %h %h %h %h %h %h %h %h %h\n", a1, a2, a3, b1, b2, b3, e1, e2, e3);
                while (($random(seed) & 3) == 0) tick(0);
                tick(1);
            end
        end
        $fclose(fd);
        drain;
        $display("lamp_light3: %0d corners (%0d lit), %0d different from light_model.py: %s", got, lit, bad, bad == 0 ? "PASS" : "FAIL");
        if (bad == 0) begin own_passed = 1; $display("the Verilog's own checks passed"); end else $display("the Verilog's own checks: WRONG: %0d wrong", bad);   // (the gate counts this line)

        // ---- (2026-11-17, the equal bench) MORE STIMULUS, for the compare alone (the Verilog is the model; none of
        // it is checked against light_model.py): 300,000 clocks of random
        // corners and normals at every size, the lamp's place, colour and range changed 1 clock in 32, both lamps'
        // tables written (1 clock in 8) and read, stops 1 clock in 4.

        for (fuzz_i = 0; fuzz_i < 300000; fuzz_i = fuzz_i + 1) begin
            @(posedge clk); #1;
            advance = ($urandom % 4 != 0);  valid_in = $urandom;  keep_x = ($urandom % 3 == 0);
            cx = sized(32);  cy = sized(32);  cz = sized(32);  nx = sized(16);  ny = sized(16);  nz = sized(16);
            if ($urandom % 32 == 0) begin lx = sized(32);  ly = sized(32);  lz = sized(32);  colour = $urandom;  range = $urandom; end
            table_write = ($urandom % 8 == 0);  which_w = $urandom;  which_r = $urandom;
            table_row = $urandom;  table_word = $urandom;
        end
        $finish;
    end
endmodule
