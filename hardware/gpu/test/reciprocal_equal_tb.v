// reciprocal_equal_tb.v (2026-11-17)
// IS GOWIN'S NETLIST OF THE RECIPROCAL THE SAME CIRCUIT AS THE VERILOG? The plain Verilog reciprocal and Gowin's netlist of
// it (its modules renamed with "_net" at the end by tools/part_netlist_check.py) stand side by side, get exactly the
// same inputs, and EVERY output is compared on EVERY clock (r and p).
// This file is reciprocal_tb.v with the netlist and the compare added by tools/make_equal_bench.py: the stimulus is that
// bench's, and its own checks still run on the Verilog; both must hold.
// 300,000 RANDOM clocks follow that bench's areas, for the compare alone (see the end).
// It runs only through tools/part_netlist_check.py (Verilator, two-state: every register starts at 0 in both).
// ----- the bench it was made from says: -----
// reciprocal_tb.v
// Test for reciprocal.v: thousands of areas (tiny to the largest a triangle can have), one per clock (the assembly
// line kept full), and the answer checked: area x (1 / area) must come out as 1 to within one part in a billion.
// Also: holding "advance" at 0 must freeze everything.
// Run it with run_tests.sh in this folder.
`timescale 1ns / 1ps

module reciprocal_equal_tb;

    reg clk = 0;
    always #5 clk = ~clk;

    reg advance = 1;
    reg [35:0] area = 1;
    wire [35:0] r;
    wire [5:0] p;

    reciprocal recip (.clk(clk), .advance(advance), .area(area), .r(r), .p(p));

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
    wire [35:0] n_r;
    wire [5:0] n_p;
    reciprocal_net recip_net (.clk(clk), .advance(advance), .area(area), .r(n_r), .p(n_p));

    //===== THE COMPARE: every output, on every clock =====
    integer equal_clocks = 0, different_clocks = 0;
    reg own_passed = 0;                       //the bench's own checks (on the Verilog) passed
    reg different_now;
    //(compared once the line has moved 16 times: everything in it then came in through the inputs. What the
    // stations hold at power-up is not the same in the two, see tools/equal_bench_edits.py; never a valid entry)
    integer moves_seen = 0;
    wire line_flushed = (moves_seen >= 16);
    always @(posedge clk) begin
        if (line_flushed) equal_clocks = equal_clocks + 1;
        different_now = 0;
        if (line_flushed && r !== n_r) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, r: Verilog %h, netlist %h", $time, r, n_r);
        end
        if (line_flushed && p !== n_p) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, p: Verilog %h, netlist %h", $time, p, n_p);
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


    integer failures = 0;
    task check(input [8*60-1:0] what, input integer got_value, input integer expected);
        if (got_value == expected) $display("  ok    %0s: %0d", what, got_value);
        else begin $display("  FAIL  %0s: got %0d, expected %0d", what, got_value, expected); failures = failures + 1; end
    endtask

    // the areas sent, in order, so each answer can be matched with its question 11 clocks later
    reg [35:0] sent [0:9999];
    integer n_sent = 0, n_checked = 0, bad = 0, worst_shift = 0;
    reg [127:0] product, one, error;

    // check one answer: area x r should be 2^(35 + p)
    task check_answer(input [35:0] a);
        begin
            product = a * r;
            one = 128'd1 << (35 + p);
            error = (product > one) ? product - one : one - product;
            if ((error << 30) > one) begin                    // more than 1 part in 2^30 (about a billionth)
                if (bad < 5) $display("        area %0d: r = %0d, p = %0d (off by %0d / 2^%0d)", a, r, p, error, 35 + p);
                bad = bad + 1;
            end
            n_checked = n_checked + 1;
        end
    endtask

    integer i, k;

    initial begin
        $display("reciprocal test: 1 / area by Newton's method, an answer every clock");
        // the areas: every power of 2 and its neighbours, then random ones of every size
        for (k = 0; k < 36; k = k + 1) begin
            sent[n_sent] = 36'd1 << k;  n_sent = n_sent + 1;
            sent[n_sent] = (36'd1 << k) + 1;  n_sent = n_sent + 1;
            if (k > 0) begin sent[n_sent] = (36'd1 << k) - 1;  n_sent = n_sent + 1; end
        end
        while (n_sent < 10000) begin
            k = $urandom % 36;
            sent[n_sent] = ({$urandom, $urandom} >> (64 - k - 1)) | 36'd1;
            n_sent = n_sent + 1;
        end

        // push one per clock; answers come out 11 clocks later
        for (i = 0; i < n_sent + 11; i = i + 1) begin
            @(negedge clk);
            if (i < n_sent) area = sent[i];
            if (i >= 11) check_answer(sent[i - 11]);
            if (i == 5000) begin                   // freeze for a while in the middle: nothing may change
                advance = 0;
                repeat (20) @(negedge clk);
                advance = 1;
                area = sent[i];
            end
        end

        $display("10,000 areas, from 1 to 2^36, one per clock (with a 20-clock freeze in the middle):");
        check("answers checked", n_checked, n_sent);
        check("answers off by more than a billionth", bad, 0);

        $display("");
        if (failures == 0) begin own_passed = 1; $display("the Verilog's own checks passed"); end
        else               $display("the Verilog's own checks: WRONG: %0d check(s) wrong", failures);

        // ---- (2026-11-17, the equal bench) MORE STIMULUS, for the compare alone (the Verilog is the model; none of
        // it is checked against light_model.py): 300,000 clocks of random
        // areas at every size (0 too, which the part's users never give), stops 1 clock in 8.

        for (fuzz_i = 0; fuzz_i < 300000; fuzz_i = fuzz_i + 1) begin
            @(posedge clk); #1;
            advance = ($urandom % 8 != 0);  area = sized(36);
        end
        $finish;
    end

endmodule
