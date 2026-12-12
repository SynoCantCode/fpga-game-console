// clipper_tb.v (2026-11-18)
// THE CLIPPER ALONE against test/clip/clip_model.py, bit for bit. test/clipper_check.py writes the triangles
// (build/clipper/in.hex) and every corner the model gives for them, in order (out.hex); this bench hands the
// triangles to clipper.v the way projection's collector does (a corner a clock, then "commit"; up to 4 waiting in
// its queue) and takes the corners that come out at random moments (so the clipper has to wait), comparing each
// with the model's: X, Y, Z, colour, u, v, which corner of its triangle it is, and what rides along.
// With -DNO_WAITS the corners are taken at once and one triangle goes in at a time: the clocks a triangle takes.
`timescale 1ns / 1ps

module clipper_tb;

    reg clk = 0;
    always #5 clk = ~clk;
    reg reset = 1;

    localparam MOST = 70000;
    reg [664:0] tri_in [0:MOST-1];          // (2026-11-19: meta is 16 bits, was 14)
    reg [233:0] corner_out [0:6*MOST-1];
    reg [31:0] counts [0:3];

    reg in_write = 0, in_commit = 0, in_cut = 0;
    reg [1:0] in_slot = 0;
    reg [215:0] in_corner = 0;
    reg [15:0] in_meta = 0;
    reg take_now = 0;
    wire oc_valid;
    wire oc_take = oc_valid && take_now;
    wire [1:0] oc_tag;
    wire signed [39:0] oc_x, oc_y, oc_z;
    wire [31:0] oc_colour, oc_u, oc_v;
    wire [15:0] oc_meta;
    wire idle;
    wire [15:0] overflowed;

    clipper dut (
        .clk(clk), .reset(reset), .near(counts[2]), .side_k(counts[3][20:0]),
        .in_write(in_write), .in_slot(in_slot), .in_corner(in_corner), .in_commit(in_commit), .in_cut(in_cut),
        .in_meta(in_meta),
        .oc_valid(oc_valid), .oc_take(oc_take), .oc_tag(oc_tag), .oc_x(oc_x), .oc_y(oc_y), .oc_z(oc_z),
        .oc_colour(oc_colour), .oc_u(oc_u), .oc_v(oc_v), .oc_meta(oc_meta), .idle(idle), .overflowed(overflowed)
    );

    wire [233:0] got = {oc_meta, oc_tag, oc_v, oc_u, oc_colour, oc_z, oc_y, oc_x};
    integer taken = 0, wrong = 0, waits = 0, f_got;
    integer clocks_now = 0, clocks_most = 0, clocks_all = 0, worked = 0;
    always @(posedge clk) begin
`ifdef NO_WAITS
        take_now <= 1;
`else
        take_now <= ($urandom % 4 == 0);
`endif
        if (oc_valid && !take_now) waits = waits + 1;
        if (oc_take) begin
            if (taken >= counts[1] || got !== corner_out[taken]) begin
                wrong = wrong + 1;
                if (wrong <= 10) $display("  corner %0d wrong: got %h, the model %h", taken, got, corner_out[taken]);
            end
            taken = taken + 1;
            $fwrite(f_got, "%h\n", got);      // (for test/clip/clip_neighbours.py check: no crack between neighbours)
        end
        // how long the clipper works on one triangle (from leaving its queue to the last corner taken)
        if (dut.step != 0) clocks_now = clocks_now + 1;
        else if (clocks_now != 0) begin
            if (clocks_now > clocks_most) clocks_most = clocks_now;
            clocks_all = clocks_all + clocks_now;  worked = worked + 1;
            clocks_now = 0;
        end
    end

    integer i, k;
    initial begin
        $readmemh("build/clipper/counts.hex", counts);
        $readmemh("build/clipper/in.hex", tri_in);
        $readmemh("build/clipper/out.hex", corner_out);
        f_got = $fopen("build/clipper/got.hex", "w");
        $display("clipper against clip_model.py: %0d triangles, %0d corners expected", counts[0], counts[1]);
        repeat (3) @(posedge clk);
        #1 reset = 0;
        for (i = 0; i < counts[0]; i = i + 1) begin
`ifdef NO_WAITS
            while (!idle) begin @(posedge clk); #1; end
`else
            while (dut.q_count >= 4) begin @(posedge clk); #1; end
            if ($urandom % 3 == 0) begin repeat ($urandom % 40) @(posedge clk); #1; end
`endif
            for (k = 0; k < 3; k = k + 1) begin
                in_write = 1;  in_slot = k;  in_corner = tri_in[i][216 * k +: 216];
                in_commit = (k == 2);  in_cut = tri_in[i][664];  in_meta = tri_in[i][663:648];
                @(posedge clk); #1;
                in_write = 0;  in_commit = 0;
`ifndef NO_WAITS
                if ($urandom % 4 == 0) begin repeat ($urandom % 5) @(posedge clk); #1; end
`endif
            end
        end
        @(posedge clk); #1;
        while (!idle) begin @(posedge clk); #1; end
        repeat (20) @(posedge clk);
        $fclose(f_got);
        $display("Results: %0d corners taken of %0d, %0d wrong, %0d clocks a corner waited, %0d dropped for too many corners",
                 taken, counts[1], wrong, waits, overflowed);
        $display("  clocks for one triangle: the most %0d, on average %0d (%0d triangles)", clocks_most,
                 worked == 0 ? 0 : clocks_all / worked, worked);
        if (wrong == 0 && taken == counts[1] && overflowed == 0)
            $display("PASSED: every check is right");
        else
            $display("FAILED");
        $finish;
    end

endmodule
