// split_mult_equal_tb.v (2026-11-20, branch split-mult)
// ARE THE ONE-BLOCK MULTIPLIES THE SAME NUMBERS AS THE MULTIPLIES THEY REPLACE?
// Three multiplies were too wide for one DSP block, so Gowin split each into pieces (the form that has given wrong
// numbers on the board). They are now written so each block multiply fits one block, the rest in plain logic:
//   1. projection SCALE:  recip_r x focal16          (36 x 21 bits)  -> 35 x 20 in a block + 1/Z's bit 35 in logic
//   2. projection TIMES:  X x {0, rf_top}            (40 x 37 bits)  -> two blocks (26 x 35 and 14 x 36) added in logic
//   3. reciprocal round 2: m x r1                    (36 x 27 bits)  -> 26 x 35 in a block + the two top bits in logic
// Each old form and its new form are written below as functions, exactly as the Verilog writes them (the same widths,
// the same signs), and given the same numbers: the edge cases (0, 1, every power of 2 and the one below it, the
// largest, the most negative) of each side against every edge case of the other, and then RANDOM numbers (random
// sizes too, so small numbers come up as often as big ones). Every answer must be the same, bit for bit.
// Also checked: (1/Z) x focal16's bit 56 is 0 for every input (what lets rf_top be 35 bits).
// Run it with run_tests.sh in this folder (RANDOM numbers per multiply: +n=<count>, 1,000,000 if not given).
`timescale 1ns / 1ps

module split_mult_equal_tb;

    //===== 1. SCALE: (1/Z) x focal16 =====
    function [56:0] rf_old(input [35:0] recip_r, input [15:0] focal);
        reg [20:0] focal16;
        begin
            focal16 = {1'b0, focal, 4'd0};
            rf_old = recip_r * focal16;
        end
    endfunction
    function [56:0] rf_new(input [35:0] recip_r, input [15:0] focal);
        reg [20:0] focal16;
        reg [54:0] low;
        reg top;
        begin
            focal16 = {1'b0, focal, 4'd0};
            low = recip_r[34:0] * focal16[19:0];
            top = recip_r[35];
            rf_new = {2'd0, low} + (top ? {2'd0, focal16[19:0], 35'd0} : 57'd0);
        end
    endfunction

    //===== 2. TIMES: X x the top bits of (1/Z) x focal16 =====
    function signed [75:0] pxy_old(input signed [39:0] xy, input [56:0] rf);
        reg [35:0] rf_top;
        begin
            rf_top = rf[56:21];
            pxy_old = xy * $signed({1'b0, rf_top});
        end
    endfunction
    function signed [75:0] pxy_new(input signed [39:0] xy, input [56:0] rf);
        reg [34:0] rf_top;
        reg [25:0] x_low;
        reg signed [13:0] x_high;
        reg [60:0] low;
        reg signed [49:0] high;
        begin
            rf_top = rf[55:21];
            x_low = xy[25:0];
            x_high = xy[39:26];
            low = x_low * rf_top;
            high = x_high * $signed({1'b0, rf_top});
            pxy_new = $signed({high, 26'd0}) + $signed({15'd0, low});
        end
    endfunction

    //===== 3. the reciprocal's round 2: m x r1 =====
    function [62:0] mr_old(input [35:0] m, input [26:0] r1);
        mr_old = m * r1;
    endfunction
    function [62:0] mr_new(input [35:0] m, input [26:0] r1);
        reg [60:0] low;
        reg [36:0] top;
        begin
            low = r1[25:0] * m[34:0];
            top = (r1[26] ? {2'd0, m[34:0]} : 37'd0) + (m[35] ? {1'b0, r1, 9'd0} : 37'd0);
            mr_new = {2'd0, low} + {top, 26'd0};
        end
    endfunction

    //===== Numbers to try =====
    //An edge case of a number "width" bits wide, never negative (k = 0 .. 2 x width + 2): 0, 1, the largest, the largest
    //- 1, then every power of 2 and the number just below it
    function [63:0] edge_unsigned(input integer width, input integer k);
        begin
            if (k == 0) edge_unsigned = 0;
            else if (k == 1) edge_unsigned = 1;
            else if (k == 2) edge_unsigned = (64'd1 << width) - 1;
            else if (k == 3) edge_unsigned = (64'd1 << width) - 2;
            else if (k % 2 == 0) edge_unsigned = 64'd1 << ((k - 4) / 2);
            else edge_unsigned = (64'd1 << ((k - 4) / 2)) - 1;
            edge_unsigned = edge_unsigned & ((64'd1 << width) - 1);
        end
    endfunction
    localparam integer EDGES = 2 * 57 + 4;     //enough for the widest number (57 bits); narrower ones repeat some
    //A signed 40-bit edge case: the unsigned ones, their negatives, and the most negative
    function signed [39:0] edge_signed40(input integer k);
        begin
            if (k == 2 * EDGES) edge_signed40 = -40'sd549755813888;          //-2^39
            else if (k >= EDGES) edge_signed40 = -$signed(edge_unsigned(39, k - EDGES));
            else edge_signed40 = edge_unsigned(39, k);
        end
    endfunction

    //A random number of up to 64 bits, then cut to a random size (so small numbers come as often as big ones)
    function [63:0] random_bits(input integer width);
        reg [63:0] v;
        integer size;
        begin
            v = {$urandom, $urandom};
            size = 1 + ($urandom % width);
            if ($urandom % 4 == 0) size = width;                              //(a quarter of them full size)
            random_bits = v & ((64'd1 << size) - 1);
        end
    endfunction

    integer n = 1000000;
    integer tries [1:3];
    integer wrong [1:3];
    integer bit56_set = 0;
    integer i, j;
    reg [35:0] a36;
    reg [15:0] f16;
    reg signed [39:0] x40;
    reg [56:0] rf;
    reg [26:0] r27;

    task try_rf(input [35:0] recip_r, input [15:0] focal);
        begin
            tries[1] = tries[1] + 1;
            if (rf_old(recip_r, focal) !== rf_new(recip_r, focal)) begin
                if (wrong[1] < 5) $display("  WRONG rf: recip_r %h focal %0d: old %h new %h", recip_r, focal,
                                           rf_old(recip_r, focal), rf_new(recip_r, focal));
                wrong[1] = wrong[1] + 1;
            end
            if (rf_old(recip_r, focal) >> 56) bit56_set = bit56_set + 1;
        end
    endtask
    task try_pxy(input signed [39:0] xy, input [56:0] r);
        begin
            tries[2] = tries[2] + 1;
            if (pxy_old(xy, r) !== pxy_new(xy, r)) begin
                if (wrong[2] < 5) $display("  WRONG pxy: x %0d rf %h: old %0d new %0d", xy, r, pxy_old(xy, r), pxy_new(xy, r));
                wrong[2] = wrong[2] + 1;
            end
        end
    endtask
    task try_mr(input [35:0] m, input [26:0] r1);
        begin
            tries[3] = tries[3] + 1;
            if (mr_old(m, r1) !== mr_new(m, r1)) begin
                if (wrong[3] < 5) $display("  WRONG mr: m %h r1 %h: old %h new %h", m, r1, mr_old(m, r1), mr_new(m, r1));
                wrong[3] = wrong[3] + 1;
            end
        end
    endtask

    initial begin
        if ($value$plusargs("n=%d", n)) ;
        for (i = 1; i <= 3; i = i + 1) begin tries[i] = 0; wrong[i] = 0; end
        $display("split multiplies: the old forms against the one-block forms, edge cases and %0d random each", n);

        //THE EDGE CASES, each side's against every one of the other side's
        for (i = 0; i < EDGES; i = i + 1)
            for (j = 0; j < EDGES; j = j + 1) begin
                try_rf(edge_unsigned(36, i), edge_unsigned(16, j));
                try_mr(edge_unsigned(36, i), edge_unsigned(27, j));
            end
        for (i = 0; i <= 2 * EDGES; i = i + 1)
            for (j = 0; j < EDGES; j = j + 1) begin
                //rf as SCALE makes it (from edge-case 1/Z and zooms), and any 56-bit number (bit 56 is always 0)
                try_pxy(edge_signed40(i), rf_new(edge_unsigned(36, j), edge_unsigned(16, j)));
                try_pxy(edge_signed40(i), rf_new(edge_unsigned(36, j), 16'hFFFF));
                try_pxy(edge_signed40(i), edge_unsigned(56, j));
            end

        //RANDOM
        for (i = 0; i < n; i = i + 1) begin
            a36 = random_bits(36);  f16 = random_bits(16);
            try_rf(a36, f16);
            x40 = random_bits(40);
            if ($urandom % 2) x40 = -x40;
            if ($urandom % 2) rf = rf_new(a36, f16); else rf = random_bits(56);
            try_pxy(x40, rf);
            r27 = random_bits(27);
            try_mr(a36, r27);
            if ($urandom % 2) try_mr({1'b1, a36[34:0]}, r27);                 //(m as the reciprocal has it: 1.xxx)
        end

        $display("  1. SCALE  recip_r x focal16:  %0d tried, %0d different", tries[1], wrong[1]);
        $display("     (1/Z) x focal16 with bit 56 set: %0d (must be 0)", bit56_set);
        $display("  2. TIMES  X x rf_top:         %0d tried, %0d different", tries[2], wrong[2]);
        $display("  3. reciprocal m x r1:         %0d tried, %0d different", tries[3], wrong[3]);
        if (wrong[1] == 0 && wrong[2] == 0 && wrong[3] == 0 && bit56_set == 0) $display("PASSED: every check is right");
        else $display("FAILED: %0d different", wrong[1] + wrong[2] + wrong[3] + bit56_set);
        $finish;
    end

endmodule
