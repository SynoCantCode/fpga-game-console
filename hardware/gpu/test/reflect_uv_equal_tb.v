`timescale 1ns/1ps
// reflect_uv_tb.v (2026-11-20): reflect_uv.v (a corner's u, v in the surroundings picture) against the whole-number
// model test/reflect/reflect_model.py, every corner exactly. The vectors: test/reflect/reflect_uv_check.py
// (build/reflect_uv/corners.hex, expected.hex). (2026-11-21: the dual-paraboloid map: the corners come in TRIANGLES,
// corner 0, 1, 2 three moves apart, sometimes 3 empty moves between two triangles, and the tag of the corner on
// station 34 is given on its move 35, junk on every other move: the triangle's half reaches all three corners.)
// The unit is fed AS THE LIGHT UNIT FEEDS IT: a corner every third move; N on the corner's move 8, N.V on move 20, V
// on move 21, and on every other move JUNK in those inputs (so a read on the wrong move shows); u, v are read after
// move 35. The line STOPS at random ("advance" = 0 on ~1 clock in 5; the inputs change to junk meanwhile: nothing may
// move). A new group's frame and picture size are set only when the unit is empty of the last group's corners (as
// projection does: its settings change only with no corner in its line), with a gap of 15 moves.
// (2026-11-20, the equal bench: made by tools/make_equal_bench.py from reflect_uv_tb.v; then 300,000 random clocks)
module reflect_uv_equal_tb;
    reg clk = 0; always #5 clk = !clk;
    localparam MAX = 65536, GAP = 15;
    reg [262:0] corners [0:MAX-1];
    reg [36:0] expected [0:MAX-1];
    integer base [0:MAX-1];                   //the move on which corner c would go in (its move 1)
    integer n = 0, fd, r, k = 0, c, bad = 0, got = 0, p_n = 0, p_nv = 0, p_v = 0, p_out = 0, seed = 7;
    reg [262:0] a; reg [36:0] b;

    reg advance = 0;
    reg signed [15:0] nx = 0, ny = 0, nz = 0, vx = 0, vy = 0, vz = 0;
    reg [14:0] nv = 0;
    reg [1:0] tag = 0;
    reg [143:0] frame = 0;
    reg [3:0] log2s = 0;
    wire [18:0] u;
    wire [17:0] v;
    reflect_uv dut (.clk(clk), .advance(advance), .normal_x(nx), .normal_y(ny), .normal_z(nz), .nv(nv),
                    .view_x(vx), .view_y(vy), .view_z(vz), .tag(tag), .frame(frame), .log2s(log2s), .u(u), .v(v));

    //===== GOWIN'S NETLIST of the same part: the same inputs, its outputs on wires of their own (n_...) =====
    wire [18:0] n_u;
    wire [17:0] n_v;
    reflect_uv_net dut_net (.clk(clk), .advance(advance), .normal_x(nx), .normal_y(ny), .normal_z(nz), .nv(nv),
        .view_x(vx), .view_y(vy), .view_z(vz), .tag(tag), .frame(frame), .log2s(log2s), .u(n_u), .v(n_v));

    //===== THE COMPARE: every output, on every clock =====
    integer equal_clocks = 0, different_clocks = 0;
    reg own_passed = 0;                       //the bench's own checks (on the Verilog) passed
    reg different_now;
    //(compared once the line has moved 40 times: everything in it then came in through the inputs. What the
    // stations hold at power-up is not the same in the two, see tools/equal_bench_edits.py; never a valid entry)
    integer moves_seen = 0;
    wire line_flushed = (moves_seen >= 40);
    always @(posedge clk) begin
        if (line_flushed) equal_clocks = equal_clocks + 1;
        different_now = 0;
        if (line_flushed && u !== n_u) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, u: Verilog %h, netlist %h", $time, u, n_u);
        end
        if (line_flushed && v !== n_v) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, v: Verilog %h, netlist %h", $time, v, n_v);
        end
        if (advance) moves_seen = moves_seen + 1;
        if (different_now) different_clocks = different_clocks + 1;
    end
    final begin
        $display("Results: %0d clocks compared (2 outputs each)", equal_clocks);
        $display("  clocks where an output is different: %0d", different_clocks);
        if (different_clocks == 0 && own_passed && equal_clocks > 1000) $display("PASSED: every check is right");
        else $display("FAILED");
    end


    initial begin
        fd = $fopen("build/reflect_uv/corners.hex", "r");
        while (!$feof(fd) && n < MAX) begin
            r = $fscanf(fd, "%h\n", a);
            if (r == 1) begin corners[n] = a; n = n + 1; end
        end
        $fclose(fd);
        fd = $fopen("build/reflect_uv/expected.hex", "r");
        for (c = 0; c < n; c = c + 1) begin r = $fscanf(fd, "%h\n", b); expected[c] = b; end
        $fclose(fd);
        for (c = 0; c < n; c = c + 1)
            base[c] = (c == 0) ? 1 : base[c - 1] + 3 + ((corners[c][261]) ? GAP : 0) + ((corners[c][262]) ? 3 : 0);
        frame = corners[0][254:111];  log2s = corners[0][258:255];
        //k = the moves made so far; the next advancing edge is move k + 1
        while (got < n) begin
            @(negedge clk);
            advance = ($random(seed) % 5) != 0;
            //junk first, then the right number on its own move
            nx = $random(seed);  ny = $random(seed);  nz = $random(seed);
            vx = $random(seed);  vy = $random(seed);  vz = $random(seed);
            nv = $random(seed);
            tag = $random(seed);
            if (advance) begin
                if (p_out < n && base[p_out] + 34 == k + 1) tag = corners[p_out][260:259];
                while (p_n < n && base[p_n] + 7 < k + 1) p_n = p_n + 1;
                if (p_n < n && base[p_n] + 7 == k + 1) begin
                    nx = corners[p_n][15:0];  ny = corners[p_n][31:16];  nz = corners[p_n][47:32];
                end
                while (p_nv < n && base[p_nv] + 19 < k + 1) p_nv = p_nv + 1;
                if (p_nv < n && base[p_nv] + 19 == k + 1) nv = corners[p_nv][110:96];
                while (p_v < n && base[p_v] + 20 < k + 1) p_v = p_v + 1;
                if (p_v < n && base[p_v] + 20 == k + 1) begin
                    vx = corners[p_v][63:48];  vy = corners[p_v][79:64];  vz = corners[p_v][95:80];
                end
            end
            @(posedge clk); #1;
            if (advance) begin
                k = k + 1;
                if (p_out < n && base[p_out] + 34 == k) begin
                    if ({v, u} !== expected[p_out]) begin
                        bad = bad + 1;
                        if (bad <= 8) $display("  corner %0d: got u %0d v %0d, the model u %0d v %0d", p_out, u, v,
                                               expected[p_out][18:0], expected[p_out][36:19]);
                    end
                    got = got + 1;
                    p_out = p_out + 1;
                    //the last corner of a group is out: the next group's settings (no corner of it has reached its move 22)
                    if (p_out < n && corners[p_out][261]) begin
                        frame = corners[p_out][254:111];  log2s = corners[p_out][258:255];
                    end
                end
            end
        end
        $display("reflect_uv: %0d corners, %0d different from reflect_model.py", n, bad);
        if (bad == 0) begin own_passed = 1; $display("the Verilog's own checks passed"); end else $display("the Verilog's own checks: WRONG: %0d wrong", bad);
        // ---- MORE STIMULUS, for the compare alone (the Verilog is the model): 300,000 clocks of random inputs of every
        // size on every clock, stops 1 clock in 4, the frame and the picture size changed 1 clock in 64 ----
        for (c = 0; c < 300000; c = c + 1) begin
            @(negedge clk);
            advance = ($random(seed) & 3) != 0;
            nx = $random(seed) >>> ($random(seed) & 15);  ny = $random(seed) >>> ($random(seed) & 15);  nz = $random(seed) >>> ($random(seed) & 15);
            vx = $random(seed) >>> ($random(seed) & 15);  vy = $random(seed) >>> ($random(seed) & 15);  vz = $random(seed) >>> ($random(seed) & 15);
            nv = ($random(seed) & 1) ? 15'd16384 : $random(seed);
            tag = $random(seed);
            if (($random(seed) & 63) == 0) begin
                frame = {$random(seed), $random(seed), $random(seed), $random(seed), $random(seed)};
                log2s = $random(seed);
            end
        end
        $finish;
    end
endmodule
