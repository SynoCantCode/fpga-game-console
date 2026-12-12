// inv_sqrt17_equal_tb.v (2026-11-17)
// IS GOWIN'S NETLIST OF 1 / SQUARE ROOT THE SAME CIRCUIT AS THE VERILOG? The plain Verilog inv_sqrt17 and Gowin's netlist of
// it (its modules renamed with "_net" at the end by tools/part_netlist_check.py) stand side by side, get exactly the
// same inputs, and EVERY output is compared on EVERY clock (y, half and valid_out).
// This file is inv_sqrt17_tb.v with the netlist and the compare added by tools/make_equal_bench.py: the stimulus is that
// bench's, and its own checks still run on the Verilog; both must hold.
// 300,000 RANDOM clocks follow that bench's numbers, for the compare alone (see the end).
// It runs only through tools/part_netlist_check.py (Verilator, two-state: every register starts at 0 in both).
// ----- the bench it was made from says: -----
`timescale 1ns/1ps
// inv_sqrt17_tb.v (2026-11-15): the 17-bit inverse square root vs light_model.py inv_sqrt_v3, every number exactly
// The numbers come from test/lighting/make_inv_sqrt_vectors.py (build/light/inv_sqrt17_vectors.hex). The line stops
// at random ("advance" = 0 on ~1 clock in 4), to check that nothing moves or gets lost while it waits.
module inv_sqrt17_equal_tb;
    reg clk = 0; always #5 clk = !clk;
    localparam MAX = 40000;
    reg [35:0] v_list [0:MAX-1];
    reg [31:0] y_list [0:MAX-1];
    reg [7:0] half_list [0:MAX-1];
    reg [35:0] v; reg valid_in = 0; reg advance = 0;
    wire [17:0] y; wire [5:0] half; wire valid_out;
    inv_sqrt17 dut (.clk(clk), .advance(advance), .v(v), .valid_in(valid_in), .y(y), .half(half), .valid_out(valid_out));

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
    wire [17:0] n_y;
    wire [5:0] n_half;
    wire  n_valid_out;
    inv_sqrt17_net dut_net (.clk(clk), .advance(advance), .v(v), .valid_in(valid_in), .y(n_y), .half(n_half),
        .valid_out(n_valid_out));

    //===== THE COMPARE: every output, on every clock =====
    integer equal_clocks = 0, different_clocks = 0;
    reg own_passed = 0;                       //the bench's own checks (on the Verilog) passed
    reg different_now;
    //(compared once the line has moved 8 times: everything in it then came in through the inputs. What the
    // stations hold at power-up is not the same in the two, see tools/equal_bench_edits.py; never a valid entry)
    integer moves_seen = 0;
    wire line_flushed = (moves_seen >= 8);
    always @(posedge clk) begin
        if (line_flushed) equal_clocks = equal_clocks + 1;
        different_now = 0;
        if (line_flushed && y !== n_y) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, y: Verilog %h, netlist %h", $time, y, n_y);
        end
        if (line_flushed && half !== n_half) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, half: Verilog %h, netlist %h", $time, half, n_half);
        end
        if (line_flushed && valid_out !== n_valid_out) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, valid_out: Verilog %h, netlist %h", $time, valid_out, n_valid_out);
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

    integer fd, n = 0, sent = 0, got = 0, bad = 0, r, seed = 5;
    reg [35:0] a; reg [31:0] b; reg [7:0] c;
    initial begin
        fd = $fopen("build/light/inv_sqrt17_vectors.hex", "r");
        while (!$feof(fd) && n < MAX) begin
            r = $fscanf(fd, "%h %h %h\n", a, b, c);
            if (r == 3) begin v_list[n] = a; y_list[n] = b; half_list[n] = c; n = n + 1; end
        end
        $fclose(fd);
        v = 1;
        while (got < n) begin
            @(negedge clk);
            advance = ($random(seed) & 3) != 0;
            if (advance) begin
                if (sent < n) begin v = v_list[sent]; valid_in = 1; sent = sent + 1; end
                else begin v = 1; valid_in = 0; end
            end
            @(posedge clk); #1;
            if (advance && valid_out) begin
                if (y !== y_list[got][17:0] || half !== half_list[got][5:0]) begin
                    bad = bad + 1;
                    if (bad <= 5) $display("  v %h: got y %h half %0d, want y %h half %0d", v_list[got], y, half, y_list[got], half_list[got]);
                end
                got = got + 1;
            end
        end
        $display("inv_sqrt17: %0d numbers, %0d different from light_model.py: %s", n, bad, bad == 0 ? "PASS" : "FAIL");
        if (bad == 0) begin own_passed = 1; $display("the Verilog's own checks passed"); end else $display("the Verilog's own checks: WRONG: %0d wrong", bad);   // (the gate counts this line)

        // ---- (2026-11-17, the equal bench) MORE STIMULUS, for the compare alone (the Verilog is the model; none of
        // it is checked against light_model.py): 300,000 clocks of random
        // numbers at every size (0 too, which the part's users never give), stops 1 clock in 4.

        for (fuzz_i = 0; fuzz_i < 300000; fuzz_i = fuzz_i + 1) begin
            @(posedge clk); #1;
            advance = ($urandom % 4 != 0);  valid_in = $urandom;  v = sized(36);
        end
        $finish;
    end
endmodule
