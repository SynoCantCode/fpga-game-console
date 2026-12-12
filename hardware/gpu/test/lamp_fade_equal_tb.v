// lamp_fade_equal_tb.v (2026-11-17)
// IS GOWIN'S NETLIST OF THE LAMP'S FADE THE SAME CIRCUIT AS THE VERILOG? The plain Verilog lamp_fade and Gowin's netlist of
// it (its modules renamed with "_net" at the end by tools/part_netlist_check.py) stand side by side, get exactly the
// same inputs, and EVERY output is compared on EVERY clock (fade and valid_out).
// This file is lamp_fade_tb.v with the netlist and the compare added by tools/make_equal_bench.py: the stimulus is that
// bench's, and its own checks still run on the Verilog; both must hold.
// 300,000 RANDOM clocks follow that bench's corners, for the compare alone (see the end).
// It runs only through tools/part_netlist_check.py (Verilator, two-state: every register starts at 0 in both).
// ----- the bench it was made from says: -----
`timescale 1ns/1ps
// lamp_fade_tb.v (2026-11-14): a lamp's fade from its table vs light_model.py's lamp_fade(), every corner exactly.
// Commands from test/lighting/make_lamp_fade_vectors.py (build/light/lamp_fade_vectors.txt): table writes and range
// changes happen only with nothing in flight (as the program does between objects); corners go through with the
// line stopping at random ("advance" = 0 on ~1 clock in 4).
module lamp_fade_equal_tb;
    reg clk = 0; always #5 clk = !clk;
    reg advance = 0, valid_in = 0, table_write = 0;
    reg [55:0] d2 = 1; reg signed [3:0] range = 0; reg [7:0] table_row = 0; reg [15:0] table_word = 0;
    wire [8:0] fade; wire valid_out;
    lamp_fade dut (.clk(clk), .advance(advance), .valid_in(valid_in), .d2(d2), .range(range),
        .table_write(table_write), .table_which(which_w), .read_which(which_r), .table_row(table_row), .table_word(table_word), .fade(fade), .valid_out(valid_out));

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
    wire [8:0] n_fade;
    wire  n_valid_out;
    lamp_fade_net dut_net (.clk(clk), .advance(advance), .valid_in(valid_in), .d2(d2), .range(range),
        .table_write(table_write), .table_which(which_w), .read_which(which_r), .table_row(table_row),
        .table_word(table_word), .fade(n_fade), .valid_out(n_valid_out));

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
        if (line_flushed && fade !== n_fade) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, fade: Verilog %h, netlist %h", $time, fade, n_fade);
        end
        if (line_flushed && valid_out !== n_valid_out) begin
            different_now = 1;
            if (different_clocks < 8) $display("  different at %0t, valid_out: Verilog %h, netlist %h", $time, valid_out, n_valid_out);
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

    localparam MAX = 64;                                  // corners in flight at most (the line is 5 long)
    reg [8:0] want [0:MAX-1];
    integer fd, r, sent = 0, got = 0, bad = 0, seed = 11, nonzero = 0, partial = 0;
    reg [7:0] c; reg [55:0] a; reg [15:0] b;
    task step; begin
        @(negedge clk);
        advance = ($random(seed) & 3) != 0;
        @(posedge clk); #1;
        if (advance && valid_out) begin
            if (fade !== want[got % MAX]) begin
                bad = bad + 1;
                if (bad <= 5) $display("  corner %0d: got fade %0d, want %0d", got, fade, want[got % MAX]);
            end
            if (want[got % MAX] != 0) nonzero = nonzero + 1;
            if (want[got % MAX] != 0 && want[got % MAX] != 256) partial = partial + 1;
            got = got + 1;
        end
    end endtask
    task drain; begin
        valid_in = 0;
        while (got < sent) step;
        @(negedge clk); advance = 0;
    end endtask
    initial begin
        fd = $fopen("build/light/lamp_fade_vectors.txt", "r");
        while (!$feof(fd)) begin
            r = $fscanf(fd, "%c", c);
            if (c == "W") begin
                r = $fscanf(fd, " %h %h\n", a, b);
                if (sent != got) drain;
                @(negedge clk); advance = 0; table_write = 1; table_row = a[7:0]; table_word = b;
                @(negedge clk); table_write = 0;
            end else if (c == "R") begin
                r = $fscanf(fd, " %h\n", a);
                if (sent != got) drain;
                range = a[3:0];
            end else if (c == "C") begin
                r = $fscanf(fd, " %h %h\n", a, b);
                // wait for a clock that moves, then put the corner in
                @(negedge clk);
                while (($random(seed) & 3) == 0) begin advance = 0; valid_in = 0; @(posedge clk); #1;
                    @(negedge clk); end
                advance = 1; valid_in = 1; d2 = a; want[sent % MAX] = b[8:0]; sent = sent + 1;
                @(posedge clk); #1;
                if (valid_out) begin
                    if (fade !== want[got % MAX]) begin
                        bad = bad + 1;
                        if (bad <= 5) $display("  corner %0d: got fade %0d, want %0d", got, fade, want[got % MAX]);
                    end
                    if (want[got % MAX] != 0) nonzero = nonzero + 1;
                    if (want[got % MAX] != 0 && want[got % MAX] != 256) partial = partial + 1;
                    got = got + 1;
                end
            end
        end
        $fclose(fd);
        drain;
        $display("lamp_fade: %0d corners (%0d lit, %0d partly), %0d different from light_model.py: %s", got, nonzero,
                 partial, bad, bad == 0 ? "PASS" : "FAIL");
        if (bad == 0) begin own_passed = 1; $display("the Verilog's own checks passed"); end else $display("the Verilog's own checks: WRONG: %0d wrong", bad);   // (the gate counts this line)

        // ---- (2026-11-17, the equal bench) MORE STIMULUS, for the compare alone (the Verilog is the model; none of
        // it is checked against light_model.py): 300,000 clocks of random
        // distances at every size, every range, BOTH lamps' tables written (1 clock in 8) and read, stops 1 clock in 4.

        for (fuzz_i = 0; fuzz_i < 300000; fuzz_i = fuzz_i + 1) begin
            @(posedge clk); #1;
            advance = ($urandom % 4 != 0);  valid_in = $urandom;  d2 = sized(56);  range = $urandom;
            table_write = ($urandom % 8 == 0);  which_w = $urandom;  which_r = $urandom;
            table_row = $urandom;  table_word = $urandom;
        end
        $finish;
    end
endmodule
