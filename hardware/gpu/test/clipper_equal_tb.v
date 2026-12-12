// clipper_equal_tb.v (2026-11-18)
// IS GOWIN'S NETLIST OF THE CLIPPER THE SAME CIRCUIT AS THE VERILOG? The plain Verilog clipper and Gowin's netlist of
// it (its modules renamed with "_net" at the end by tools/part_netlist_check.py) stand side by side, get exactly the
// same inputs, and EVERY output is compared on EVERY clock: the corner out (X, Y, Z, colour, u, v, which corner, what
// rides along), "valid", "idle" and the overflow count.
// Why: the clipper's multiplier is a DSP block used in two halves, with a rounding number added between them and
// the two products added after: the kind of thing Gowin has built wrong before (lamp_light3's split multiply).
// The stimulus: clipper_tb.v's (build/clipper/in.hex from test/clipper_check.py: pairs of neighbours, triangles
// round all five planes, the widest numbers), up to 4 triangles waiting, the corners taken at random moments.
// It runs only through tools/part_netlist_check.py (Verilator, two-state: every register starts at 0 in both).
`timescale 1ns / 1ps

module clipper_equal_tb;

    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;

    localparam MOST = 70000;
    reg [664:0] tri_in [0:MOST-1];          // (2026-11-19: meta is 16 bits, was 14)
    reg [31:0] counts [0:3];

    reg in_write = 0, in_commit = 0, in_cut = 0;
    reg [1:0] in_slot = 0;
    reg [215:0] in_corner = 0;
    reg [15:0] in_meta = 0;
    reg take_now = 0;

    // every output of one clipper in one row of bits
    localparam OUTS = 1 + 2 + 120 + 32 + 64 + 16 + 1 + 16;
    wire [OUTS-1:0] a, b;                     // a = the Verilog, b = Gowin's netlist
    wire oc_take = a[0] && take_now;          // (both get the Verilog's "take": the same inputs to both)

`define CLIPPER_PORTS(o) ( \
        .clk(clk), .reset(reset), .near(counts[2]), .side_k(counts[3][20:0]), \
        .in_write(in_write), .in_slot(in_slot), .in_corner(in_corner), .in_commit(in_commit), .in_cut(in_cut), \
        .in_meta(in_meta), \
        .oc_valid(o[0]), .oc_take(oc_take), .oc_tag(o[2:1]), .oc_x(o[3 +: 40]), .oc_y(o[43 +: 40]), .oc_z(o[83 +: 40]), \
        .oc_colour(o[123 +: 32]), .oc_u(o[155 +: 32]), .oc_v(o[187 +: 32]), .oc_meta(o[219 +: 16]), .idle(o[235]), \
        .overflowed(o[236 +: 16]))

    clipper verilog `CLIPPER_PORTS(a);
    clipper_net netlist `CLIPPER_PORTS(b);

    integer clocks = 0, different_clocks = 0, taken = 0, waits = 0, n;
    integer first_bit;
    always @(posedge clk) begin
        take_now <= ($urandom % 4 == 0);
        if (!reset) begin
            clocks = clocks + 1;
            if (a !== b) begin
                different_clocks = different_clocks + 1;
                if (different_clocks <= 8) begin
                    first_bit = 0;
                    for (n = OUTS - 1; n >= 0; n = n - 1) if (a[n] !== b[n]) first_bit = n;
                    $display("  different at %0t, first at bit %0d: Verilog %h", $time, first_bit, a);
                    $display("                                       netlist %h", b);
                end
            end
            if (oc_take) taken = taken + 1;
            if (a[0] && !take_now) waits = waits + 1;
        end
    end

    integer i, k;
    initial begin
        $readmemh("build/clipper/counts.hex", counts);
        $readmemh("build/clipper/in.hex", tri_in);
        $display("clipper, Verilog against Gowin's netlist: %0d triangles, every output on every clock", counts[0]);
        repeat (3) @(posedge clk);
        #1 reset = 0;
        for (i = 0; i < counts[0]; i = i + 1) begin
            while (verilog.q_count >= 4) begin @(posedge clk); #1; end
            if ($urandom % 3 == 0) begin repeat ($urandom % 40) @(posedge clk); #1; end
            for (k = 0; k < 3; k = k + 1) begin
                in_write = 1;  in_slot = k;  in_corner = tri_in[i][216 * k +: 216];
                in_commit = (k == 2);  in_cut = tri_in[i][664];  in_meta = tri_in[i][663:648];
                @(posedge clk); #1;
                in_write = 0;  in_commit = 0;
                if ($urandom % 4 == 0) begin repeat ($urandom % 5) @(posedge clk); #1; end
            end
        end
        @(posedge clk); #1;
        while (!a[235]) begin @(posedge clk); #1; end
        repeat (20) @(posedge clk);
        $display("Results: %0d clocks compared, %0d corners taken of %0d, %0d clocks a corner waited", clocks, taken,
                 counts[1], waits);
        $display("  clocks where an output is different: %0d", different_clocks);
        if (different_clocks == 0 && taken == counts[1] && taken > 1000 && waits > 1000)
            $display("PASSED: every check is right");
        else
            $display("FAILED");
        $finish;
    end

endmodule
